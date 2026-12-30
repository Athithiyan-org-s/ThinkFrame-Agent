"""Explicit local Transformers inference; never downloads models or executes tools."""
import hmac
import inspect
import json
import logging
import os
import re
import signal
import sys
import socket
import select
import threading
import time
from uuid import uuid4
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from provenance import approved_model, object_pairs

# Set before importing torch/transformers. No network model resolution.
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"

MODEL = "thinkframe-local"
if os.getenv("THINKFRAME_BIND_ARTIFACT") == "true":
    device=os.environ["THINKFRAME_REGISTRY_DEVICE"]
    identity="cpu" if device=="cpu" else os.environ["THINKFRAME_GPU_UUID"]
    MODEL += "-" + os.environ["THINKFRAME_TORCH_MODEL_MANIFEST_SHA256"] + "-transformers-" + identity
MAX_CONTEXT = 4096
MAX_BODY = 32768


def model_directory():
    if os.getenv("THINKFRAME_TORCH_POOL"):
        digest = os.environ["THINKFRAME_TORCH_MODEL_MANIFEST_SHA256"]
        if not re.fullmatch("[0-9a-f]{64}", digest) or digest not in os.environ["THINKFRAME_TORCH_POOL"].split(","):
            raise ValueError("Unapproved artifact")
        root = Path("/models/pool") / digest
        if root.is_symlink() or (root / "approved").is_symlink():
            raise ValueError("Unapproved directory")
        return root
    return Path("/models")


def configuration():
    manifest = approved_model(model_directory() / "approved", model_directory() / "manifest.json",
                              os.environ["THINKFRAME_TORCH_MODEL_MANIFEST_SHA256"])
    token_path = Path("/run/secrets/local-model-token")
    with token_path.open("rb") as stream:
        raw = stream.read(259)
    if len(raw) > 258:
        raise ValueError("Invalid token length")
    key = raw.decode("ascii").strip()
    if not re.fullmatch(r"[a-zA-Z0-9_-]{32,256}", key):
        raise ValueError("Invalid local authorization configuration")
    device = os.getenv("THINKFRAME_TORCH_DEVICE", "cpu")
    if device not in {"cpu", "cuda"}:
        raise ValueError("Explicit cpu or cuda device required")
    if os.getenv("THINKFRAME_BIND_ARTIFACT") == "true" and (
        os.getenv("THINKFRAME_REGISTRY_ENGINE") != "transformers"
        or os.getenv("THINKFRAME_REGISTRY_DEVICE") != device
        or os.getenv("THINKFRAME_REGISTRY_ARTIFACT") != os.environ["THINKFRAME_TORCH_MODEL_MANIFEST_SHA256"]
    ):
        raise ValueError("Mismatched deployment")
    return manifest, key, device


def parse_request(raw):
    data = json.loads(raw.decode("utf-8"), object_pairs_hook=object_pairs)
    required={"model","messages","max_tokens","stream","n","cache_prompt"}
    if not isinstance(data,dict) or not required<=set(data) or set(data)-required-{"stream_options"}:
        raise ValueError("Invalid completion request")
    stream=data["stream"]
    if (data["model"]!=MODEL or type(stream) is not bool or type(data["n"]) is not int
            or data["n"]!=1 or data["cache_prompt"] is not False
            or (stream and (data.get("stream_options")!={"include_usage":True}
                             or data["stream_options"]["include_usage"] is not True))
            or (not stream and "stream_options" in data)):
        raise ValueError("Unsupported completion options")
    maximum = data["max_tokens"]
    if type(maximum) is not int or not 1 <= maximum <= 512:
        raise ValueError("Invalid token limit")
    messages = data["messages"]
    if not isinstance(messages,list) or not 1 <= len(messages) <= 16:
        raise ValueError("Invalid conversation")
    for message in messages:
        if (not isinstance(message,dict) or set(message)!={"role","content"}
                or message["role"] not in {"system","user","assistant"}
                or not isinstance(message["content"],str) or not message["content"].strip()):
            raise ValueError("Invalid message")
    if sum(len(m["content"].encode("utf-8")) for m in messages)>8192 or not any(m["role"]=="user" for m in messages):
        raise ValueError("Context limit")
    return messages,maximum,stream


class Engine:
    def __init__(self, device):
        import torch
        from transformers import AutoConfig, AutoModelForCausalLM, AutoTokenizer

        self.torch = torch
        torch.set_num_threads(4)
        torch.set_num_interop_threads(1)
        self.device = device
        self.slot = threading.Lock()
        self.release_failed = False
        if device == "cuda":
            from admission import admit_cuda
            registered=os.getenv("THINKFRAME_BIND_ARTIFACT")=="true"
            if registered and not os.getenv("THINKFRAME_GPU_UUID"):
                raise RuntimeError("Explicit CUDA device identity required")
            budget = int(os.environ["THINKFRAME_TORCH_GPU_MEMORY_MIB"])
            self.cuda_budget = budget * 1024**2
            admit_cuda(torch, budget, maximum_mib=131072,
                       require_lock=registered)
            self.before_load = torch.cuda.mem_get_info(0)[0]
        root=str(model_directory() / "approved")
        config=AutoConfig.from_pretrained(root,local_files_only=True,trust_remote_code=False)
        if getattr(config,"is_encoder_decoder",False) or getattr(config,"auto_map",None):
            raise ValueError("Unsupported local causal model")
        positions=getattr(config,"max_position_embeddings",None)
        if type(positions) is not int or positions<128:
            raise ValueError("Model context metadata unavailable")
        self.advertised_context=positions
        self.configured_context=MAX_CONTEXT
        self.tokenizer=AutoTokenizer.from_pretrained(root,local_files_only=True,trust_remote_code=False)
        if not self.tokenizer.chat_template or self.tokenizer.eos_token_id is None:
            raise ValueError("Approved chat template and EOS required")
        self.model=AutoModelForCausalLM.from_pretrained(
            root,config=config,local_files_only=True,trust_remote_code=False,use_safetensors=True,
            dtype=torch.float32 if device=="cpu" else torch.float16)
        if sum(p.numel() for p in self.model.parameters())>2_000_000_000:
            raise ValueError("Local parameter limit exceeded")
        self.model.to(device)
        self.model.eval()
        # Generic fast tokenizers can emit segment IDs even for decoder-only
        # models whose generate() rejects them before producing a token.
        self.accepts_segments = "token_type_ids" in inspect.signature(self.model.forward).parameters
        loaded=getattr(self.model.config,"max_position_embeddings",None)
        if type(loaded) is not int or loaded<128:
            raise ValueError("Loaded model context unavailable")
        tokenizer_limit=getattr(self.tokenizer,"model_max_length",None)
        # Transformers uses a very large sentinel for tokenizers with no limit.
        if type(tokenizer_limit) is int and 128<=tokenizer_limit<=2147483647:
            loaded=min(loaded,tokenizer_limit)
        self.loaded_context=loaded
        self.context=min(self.advertised_context,self.configured_context,self.loaded_context)

    def prepare(self,messages,maximum):
        # Count the exact approved chat template. Do not truncate user text.
        inputs=self.tokenizer.apply_chat_template(messages,add_generation_prompt=True,
            tokenize=True,return_dict=True,return_tensors="pt")
        if not self.accepts_segments:
            inputs.pop("token_type_ids", None)
        prompt_tokens=int(inputs["input_ids"].shape[-1])
        if not 1<=prompt_tokens or prompt_tokens+maximum>self.context:
            raise ValueError("Context limit")
        return inputs,prompt_tokens

    def capacity(self):
        if self.device != "cuda":
            return None
        cuda = self.torch.cuda
        cuda.synchronize()
        free, _ = cuda.mem_get_info()
        reserved = cuda.memory_reserved()
        allocated = cuda.memory_allocated()
        # Cached allocator blocks can be reused but are not device-free bytes.
        reusable = max(0, reserved - allocated)
        available = min(self.cuda_budget - allocated, free + reusable - 64 * 1024**2)
        return {"device_free_bytes": free, "allocated_bytes": allocated,
                "reserved_bytes": reserved, "available_bytes": max(0, available)}

    def request_bytes(self, prompt, maximum):
        config = self.model.config
        heads = config.num_attention_heads
        width = getattr(config, "head_dim", None) or config.hidden_size // heads
        kv_heads = getattr(config, "num_key_value_heads", None) or heads
        layers = config.num_hidden_layers
        if any(type(n) is not int or n < 1 for n in (width, heads, kv_heads, layers)):
            raise ValueError("Missing attention geometry")
        # Batch one, no beams. Include K and V, prefill activations and logits.
        item = self.model.dtype.itemsize
        kv = 2 * layers * kv_heads * width * (prompt + maximum) * item
        prefill = prompt * (8 * config.hidden_size * item + 4 * config.vocab_size)
        return kv + prefill + 64 * 1024**2

    def complete(self,messages,maximum,on_text=None,disconnected=None):
        if not self.slot.acquire(blocking=False):
            raise RuntimeError("Inference slot busy")
        request_id = uuid4().hex
        before = after = None
        amount = 0
        outcome = "rejected"
        try:
            if self.release_failed:
                raise RuntimeError("Device recovery required")
            inputs, prompt = self.prepare(messages, maximum)
            before = self.capacity()
            if before is not None:
                amount = self.request_bytes(prompt, maximum)
                if amount > before["available_bytes"]:
                    raise RuntimeError("Insufficient live CUDA capacity")
            outcome = "interrupted"
            try:
                answer = self._generate(inputs, prompt, maximum, on_text, disconnected)
                outcome = "completed"
                return answer
            except self.torch.cuda.OutOfMemoryError:
                outcome = "out_of_memory"
            except ConnectionError:
                outcome = "disconnected"
            except Exception:
                outcome = "failed"
            if outcome == "disconnected":
                raise ConnectionAbortedError
            if outcome == "failed":
                raise RuntimeError("Generation interrupted")
            # Leave the exception scope before reclaiming allocator blocks.
            raise RuntimeError("CUDA allocation failed")
        finally:
            try:
                if self.device == "cuda" and outcome != "rejected":
                    try:
                        self.torch.cuda.synchronize()
                        self.torch.cuda.empty_cache()
                        after = self.capacity()
                    except RuntimeError:
                        self.release_failed = True
                        raise
            finally:
                self.slot.release()
                logging.info("local_generation %s", json.dumps({
                    "request_id": request_id, "outcome": outcome,
                    "peer_disconnected": disconnected is not None and disconnected(),
                    "generation_exited": outcome != "rejected", "slot_released": True,
                    "estimated_bytes": amount, "before": before, "after": after,
                    "recovery_required": self.release_failed,
                }))

    def _generate(self,inputs,prompt_tokens,maximum,on_text=None,disconnected=None):
        torch=self.torch
        inputs={key:value.to(self.device) for key,value in inputs.items()}
        start=time.monotonic()
        fragments=[]
        output_bytes=0
        kwargs={}
        if disconnected is not None:
            from transformers import StoppingCriteria, StoppingCriteriaList

            class PeerGone(StoppingCriteria):
                def __call__(self, input_ids, scores, **options):
                    return disconnected()

            kwargs["stopping_criteria"] = StoppingCriteriaList([PeerGone()])
        if on_text is not None:
            from transformers import TextStreamer
            class BoundedStreamer(TextStreamer):
                def on_finalized_text(self,text,stream_end=False):
                    nonlocal output_bytes
                    if time.monotonic()-start>50:
                        raise ValueError("Generation deadline")
                    if text:
                        output_bytes+=len(text.encode("utf-8"))
                        if output_bytes>32768:
                            raise ValueError("Local output bound")
                        fragments.append(text)
                        # A failed write aborts generation at the next streamer
                        # callback; no extra background inference thread.
                        on_text(text)
            kwargs["streamer"]=BoundedStreamer(self.tokenizer,skip_prompt=True,skip_special_tokens=True)
        if disconnected is not None and disconnected():
            raise ConnectionAbortedError
        with torch.inference_mode():
            result=self.model.generate(**inputs,**kwargs,max_new_tokens=maximum,do_sample=False,
                num_beams=1,use_cache=True,max_time=45,
                pad_token_id=self.tokenizer.pad_token_id if self.tokenizer.pad_token_id is not None else self.tokenizer.eos_token_id,
                return_dict_in_generate=False)
        if disconnected is not None and disconnected():
            raise ConnectionAbortedError
        generated=result[0,prompt_tokens:]
        count=int(generated.shape[-1])
        if not 1<=count<=maximum or time.monotonic()-start>50:
            raise ValueError("Generation bound")
        answer="".join(fragments) if on_text is not None else self.tokenizer.decode(generated,skip_special_tokens=True)
        if not answer.strip() or len(answer.encode("utf-8"))>32768:
            raise ValueError("Invalid model output")
        eos=self.model.generation_config.eos_token_id
        if isinstance(eos,int):
            eos=[eos]
        finish="stop" if int(generated[-1]) in (eos or []) else "length"
        return {"model":MODEL,"choices":[{"message":{"role":"assistant","content":answer},
                "finish_reason":finish}],"usage":{"prompt_tokens":prompt_tokens,
                "completion_tokens":count,"total_tokens":prompt_tokens+count}}


class Server(HTTPServer):
    # Single request at a time; no unbounded inference thread/queue.
    request_queue_size=4
    def get_request(self):
        conn,addr=super().get_request()
        conn.settimeout(6)
        return conn,addr


class Handler(BaseHTTPRequestHandler):
    server_version="ThinkFrameLocal"
    sys_version=""
    protocol_version="HTTP/1.0"

    def log_message(self,*args):
        # Do not log prompts, credentials, paths or exceptions.
        pass

    def reply(self,status,payload):
        data=json.dumps(payload,ensure_ascii=True,allow_nan=False).encode("ascii")
        self.send_response(status)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.send_header("Connection","close")
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        headers=self.headers.get_all("Authorization",[])
        if len(headers)!=1 or len(headers[0])>264:
            return False
        return hmac.compare_digest(headers[0].encode("utf-8"),("Bearer "+self.server.key).encode("ascii"))

    def do_GET(self):
        if not self.authorized():
            self.reply(401,{"error":"unauthorized"});return
        if self.path=="/health":
            engine=self.server.engine
            if engine.release_failed:
                self.reply(503, {"error": "device_recovery_required"})
                return
            self.reply(200,{"status":"ok","model":MODEL,"context":engine.context,
                "advertised_context":engine.advertised_context,"configured_context":engine.configured_context,
                "loaded_context":engine.loaded_context,"device":engine.device})
        else:
            self.reply(404,{"error":"not_found"})

    def disconnected(self):
        # The body is fully consumed. Peek only after readiness so the model
        # thread never waits for input or consumes a following HTTP request.
        try:
            readable, _, failed = select.select([self.connection], [], [self.connection], 0)
            return bool(failed) or (bool(readable) and
                self.connection.recv(1, socket.MSG_PEEK | getattr(socket, "MSG_DONTWAIT", 0)) == b"")
        except (BlockingIOError, InterruptedError):
            return False
        except (OSError, ValueError):
            return True

    def do_POST(self):
        if not self.authorized():
            self.reply(401,{"error":"unauthorized"});return
        if self.path not in ("/v1/chat/completions","/v1/chat/completions/input_tokens"):
            self.reply(404,{"error":"not_found"});return
        lengths=self.headers.get_all("Content-Length",[])
        if (self.headers.get("Transfer-Encoding") is not None or len(lengths)!=1
                or len(self.headers.get_all("Content-Type",[])) != 1
                or self.headers.get_all("Content-Encoding",["identity"]) != ["identity"]
                or not re.fullmatch(r"[0-9]{1,5}",lengths[0]) or not 1<=int(lengths[0])<=MAX_BODY
                or self.headers.get("Content-Type","").split(";",1)[0].strip().lower()!="application/json"):
            self.reply(400,{"error":"invalid_request"});return
        try:
            raw=self.rfile.read(int(lengths[0]))
            if len(raw)!=int(lengths[0]):
                raise ValueError
            messages,maximum,stream=parse_request(raw)
        except (ValueError,TypeError,RecursionError,UnicodeError,socket.timeout):
            self.reply(400,{"error":"invalid_request"});return
        if self.path=="/v1/chat/completions/input_tokens":
            if stream:
                self.reply(400,{"error":"invalid_request"});return
            try:
                engine = self.server.engine
                _,count=engine.prepare(messages,maximum)
                if engine.release_failed or engine.slot.locked():
                    self.reply(503, {"error":"capacity_unavailable"})
                    return
                capacity = engine.capacity()
                if capacity is not None and engine.request_bytes(count, maximum) > capacity["available_bytes"]:
                    self.reply(503, {"error":"capacity_unavailable"})
                    return
            except Exception:
                self.reply(400,{"error":"context_unavailable"});return
            self.reply(200,{"object":"response.input_tokens","input_tokens":count,
                "capacity_checked": capacity is not None,
                "device_identity": os.getenv("THINKFRAME_GPU_UUID") if capacity is not None else None})
            return
        if stream:
            self.stream_completion(messages,maximum)
            return
        try:
            result=self.server.engine.complete(messages,maximum,disconnected=self.disconnected)
        except ConnectionError:
            self.close_connection=True
            return
        except Exception:
            self.reply(503,{"error":"local_model_unavailable"});return
        self.reply(200,result)

    def stream_completion(self,messages,maximum):
        identifier="chatcmpl-"+uuid4().hex
        created=int(time.time())
        def send(choices,usage=None):
            row={"id":identifier,"object":"chat.completion.chunk","created":created,
                 "model":MODEL,"choices":choices}
            if usage is not None:
                row["usage"]=usage
            raw=json.dumps(row,ensure_ascii=True,allow_nan=False,separators=(",",":")).encode("ascii")
            self.wfile.write(b"data: "+raw+b"\n\n")
            self.wfile.flush()
        try:
            self.send_response(200)
            self.send_header("Content-Type","text/event-stream")
            self.send_header("Cache-Control","no-store")
            self.send_header("Connection","close")
            self.end_headers()
            send([{"index":0,"delta":{"role":"assistant"},"finish_reason":None}])
            def delta(text):
                send([{"index":0,"delta":{"content":text},"finish_reason":None}])
            result=self.server.engine.complete(messages,maximum,on_text=delta,disconnected=self.disconnected)
            send([{"index":0,"delta":{},"finish_reason":result["choices"][0]["finish_reason"]}])
            send([],result["usage"])
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except Exception:
            # Do not emit a successful terminator or leak exception detail.
            # The core treats premature EOF as interruption.
            self.close_connection=True


def main():
    try:
        _,key,device=configuration()
        engine=Engine(device)
        server=Server(("127.0.0.1",8040),Handler)
        server.key=key
        server.engine=engine
    except Exception:
        raise SystemExit("Approved local Transformers model unavailable") from None
    logging.basicConfig(level=logging.INFO)
    logging.info("Local Transformers inference ready")
    with server:
        if not os.getenv("THINKFRAME_TORCH_POOL"):
            server.serve_forever(poll_interval=0.5)
            return
        draining = threading.Event()
        signal.signal(signal.SIGUSR1, lambda *_: draining.set())
        server.timeout = .25
        ready = int(sys.argv[2])
        capacity = engine.capacity()
        if capacity is not None and capacity["available_bytes"] <= 0:
            raise SystemExit("No remaining request capacity")
        if capacity is not None:
            capacity["before_load"] = engine.before_load
        os.write(ready, json.dumps(capacity, allow_nan=False).encode("ascii"))
        os.close(ready)
        # No admission until the supervisor commits readiness. EOF also
        # fences an orphan after supervisor loss, after its current request.
        control = int(sys.argv[3])
        if os.read(control, 1) != b"1":
            return
        while not draining.is_set() and not select.select([control], [], [], 0)[0]:
            server.handle_request()
            if engine.release_failed:
                break


if __name__=="__main__":
    if os.getenv("THINKFRAME_TORCH_POOL") and len(sys.argv) == 1:
        from residency import supervise
        supervise()
    else:
        main()

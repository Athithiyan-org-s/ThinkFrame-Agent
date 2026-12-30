"""Isolated, serial, offline speech recognition. No database or network access.

CPU inference runs in a bounded child and releases its slot only after that
process group has been reaped. The separately configured resident CUDA path
keeps its existing device lease and never becomes an implicit CPU fallback.
"""
import asyncio
from time import monotonic
import contextlib
import ctypes
import io
from numbers import Integral
import json
import os
import re
import resource
from pathlib import Path
import signal
import socket
import stat
import subprocess
import sys
import wave

from provenance import approved_model, object_pairs
from speech_receipts import SpeechAuthority, DELEGATED, SEAL
from datetime import datetime, timezone

SOCKET = Path("/run/thinkframe/speech/recognizer.sock")
LIMIT = 4 * 1024 * 1024
STATUS = b"STATUS".ljust(64,b"\0")
TIMED = 1<<31
CAPTION_LIMIT = 16384
STATUS_LIMIT = 2048
CPU_CHILD_SECONDS = 160
CPU_CHILD_WALL_SECONDS = 80
CPU_CODEC_SECONDS = 60
CPU_MEMORY_MIB = 4096
CHILD_OUTPUT_LIMIT = CAPTION_LIMIT+STATUS_LIMIT+8


class NoAudioError(ValueError):
    pass


def compressed_pcm(raw,timing=None):
    import imageio_ffmpeg
    if raw[:4]==b"fLaC":
        mux="flac"
    elif raw[:4]==b"OggS":
        mux="ogg"
    elif raw[:3]==b"ID3" or (len(raw)>2 and raw[0]==0xff and raw[1]&0xe0==0xe0):
        mux="mp3"
    elif raw[4:8]==b"ftyp":
        mux="mov"
    elif raw[:4]==b"\x1aE\xdf\xa3":
        mux="matroska"
    else:
        raise ValueError("Unsupported media container")
    command=[imageio_ffmpeg.get_ffmpeg_exe(),"-hide_banner","-nostats","-v","info" if timing is not None else "error","-nostdin","-protocol_whitelist","pipe",
             "-threads","1","-filter_threads","1","-max_pixels","4194304","-f",mux]
    if mux=="mov":
        command.extend(["-enable_drefs","0"])
    if timing is not None:
        command.append("-copyts")
    command.extend(["-i","pipe:0","-map","0:a:0?","-vn","-sn","-dn","-map_metadata","-1"])
    if timing is not None:
        command.extend(["-af","aformat=sample_fmts=s16:sample_rates=16000:channel_layouts=mono,atrim=duration=20,asettb=1/16000,ashowinfo"])
    command.extend(["-t","20","-ac","1","-ar","16000","-f","s16le","pipe:1"])
    try:
        if os.getenv("THINKFRAME_SPEECH_DEVICE","cpu")=="cpu":
            # An exec wrapper sets a distinct codec CPU ceiling. A Python
            # preexec_fn would run after forking a loaded, threaded Torch model.
            command=[sys.executable,__file__,"codec",str(os.getpid()),*command[1:]]
        result=subprocess.run(command,input=raw,stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                              check=True,timeout=20)
    except subprocess.CalledProcessError as error:
        detail=error.stderr[-2048:].lower() if error.stderr else b""
        if b"does not contain any stream" in detail or b"matches no streams" in detail:
            raise NoAudioError("No audio stream") from None
        raise ValueError("Media decode failed") from None
    pcm=result.stdout
    if not pcm:
        raise NoAudioError("No audio stream")
    count=len(pcm)//2
    check_pcm(count,16000,1,2)
    if len(pcm)!=count*2:
        raise ValueError("Incomplete decoded audio")
    if timing is not None and len(result.stderr)<=262144:
        # ashowinfo reports the actual resampled PCM frame timestamps in the
        # explicit 1/16000 time base. Discontinuities or trimmed output make
        # cross-stream alignment unavailable, never an invented origin.
        log=result.stderr.decode("utf-8",errors="replace")
        rows=re.findall(r"\[Parsed_ashowinfo_[^\]]+\]\s+n:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:[^\r\n]*?rate:16000\s+nb_samples:(\d+)",log)
        total=0;first=None;valid=bool(rows)
        for i,(index,pts,samples) in enumerate(rows):
            pts,samples=int(pts),int(samples)
            if first is None:
                first=pts
            if (int(index)!=i or pts!=first+total or samples<=0 or samples>count):
                valid=False;break
            total+=samples
        if valid and total==count and abs(first)<=86400*16000:
            # Millisecond rounding is explicitly limited to +/-1ms.
            timing["timeline_start_ms"]=round(first*1000/16000)
    return bytearray(pcm)


def pcm_frames(raw,timing=None):
    """Read bounded PCM or decode supported offline audio/video containers."""
    if not 44 <= len(raw) <= LIMIT:
        raise ValueError("Audio size")
    if raw[:4] == b"RIFF" and raw[8:12] == b"WAVE":
        if int.from_bytes(raw[4:8],"little")+8 != len(raw):
            raise ValueError("WAV length")
        with wave.open(io.BytesIO(raw), "rb") as wav:
            count, rate, channels = wav.getnframes(), wav.getframerate(), wav.getnchannels()
            width = wav.getsampwidth()
            if wav.getcomptype() != "NONE":
                raise ValueError("Unsupported recording")
            check_pcm(count, rate, channels, width)
            samples = bytearray(wav.readframes(count))
        little = True
    elif raw[:4] == b"FORM" and raw[8:12] == b"AIFF":
        if int.from_bytes(raw[4:8],"big")+8 != len(raw):
            raise ValueError("AIFF length")
        offset, chunks, common, samples = 12, 0, None, None
        while offset < len(raw):
            chunks += 1
            if chunks > 256 or offset+8 > len(raw):
                raise ValueError("Invalid chunk")
            tag = raw[offset:offset+4]
            size = int.from_bytes(raw[offset+4:offset+8],"big")
            start = offset+8
            end = start+size
            if end+(size&1) > len(raw):
                raise ValueError("Truncated chunk")
            if tag == b"COMM":
                if common is not None or size != 18:
                    raise ValueError("Invalid common chunk")
                channels = int.from_bytes(raw[start:start+2],"big")
                count = int.from_bytes(raw[start+2:start+6],"big")
                bits = int.from_bytes(raw[start+6:start+8],"big")
                if bits not in (8,16,24,32):
                    raise ValueError("Unsupported sample width")
                width = bits//8
                exponent = int.from_bytes(raw[start+8:start+10],"big")
                mantissa = int.from_bytes(raw[start+10:end],"big")
                # Positive, normalized 80-bit extended integer sample rate.
                if not 0x400B <= exponent <= 0x400E or mantissa < 1<<63:
                    raise ValueError("Invalid sample rate")
                shift = 63-(exponent-16383)
                rate, fraction = divmod(mantissa,1<<shift)
                if fraction:
                    raise ValueError("Noninteger sample rate")
                check_pcm(count, rate, channels, width)
                common = (count,rate,channels,width)
            elif tag == b"SSND":
                if samples is not None or size < 8 or raw[start:start+8] != bytes(8):
                    raise ValueError("Unsupported sound chunk")
                samples = bytearray(raw[start+8:end])
            offset = end+(size&1)
        if common is None or samples is None:
            raise ValueError("Missing audio")
        count,rate,channels,width = common
        little = False
    else:
        samples=compressed_pcm(raw,timing=timing)
        count=len(samples)//2
        rate,channels,width,little=16000,1,2,True
    if len(samples) != width*channels*count:
        raise ValueError("Incomplete audio")
    return samples,count,rate,channels,width,little


def check_pcm(count, rate, channels, width):
    if (channels not in (1,2) or width not in (1,2,3,4)
            or not 8000 <= rate <= 48000 or not (rate+3)//4 <= count <= 20*rate
            or count*channels*width > LIMIT):
        raise ValueError("Unsupported recording")


def decode_frames(tokenizer, frames, timed):
    # CTC must group repetitions before removing blanks. Dropping special
    # IDs first shortens the timeline and joins letters separated by silence.
    blank = tokenizer.pad_token_id
    hidden = set(tokenizer.all_special_ids) - {tokenizer.word_delimiter_token_id}
    tokens = [blank if token in hidden else token for token in frames]
    return tokenizer.decode(tokens, skip_special_tokens=False, output_word_offsets=timed)


def recognizer():
    root = Path("/models/approved")
    digest = os.environ["THINKFRAME_SPEECH_DIGEST"]
    manifest=approved_model(root, Path("/models/manifest.json"), digest)
    import torch
    from transformers import Wav2Vec2CTCTokenizer, Wav2Vec2FeatureExtractor, Wav2Vec2ForCTC

    torch.set_num_threads(2)
    device = os.getenv("THINKFRAME_SPEECH_DEVICE", "cpu")
    if device == "cuda":
        from admission import admit_cuda
        if not os.environ.get("THINKFRAME_GPU_UUID"):
            raise RuntimeError("Approved speech GPU identity required")
        admit_cuda(torch, int(os.environ["THINKFRAME_SPEECH_GPU_MEMORY_MIB"]),
                   maximum_mib=32768, headroom_mib=256, require_lock=True)
    elif device != "cpu" or os.getenv("THINKFRAME_SPEECH_GPU_MEMORY_MIB"):
        raise RuntimeError("Invalid speech device policy")
    tokenizer = Wav2Vec2CTCTokenizer.from_pretrained(root, local_files_only=True)
    features = Wav2Vec2FeatureExtractor.from_pretrained(root, local_files_only=True)
    model = Wav2Vec2ForCTC.from_pretrained(root, local_files_only=True, use_safetensors=True).to(device).eval()
    if (features.sampling_rate != 16000 or model.config.vocab_size != len(tokenizer)
            or type(tokenizer.pad_token_id) is not int or tokenizer.pad_token_id != model.config.pad_token_id
            or tokenizer.pad_token_id == tokenizer.word_delimiter_token_id):
        raise ValueError("Incompatible speech profile")

    stride=getattr(model.config,"inputs_to_logits_ratio",None)
    timed_supported=(type(stride) is int and 1<=stride<=16000
                     and type(tokenizer.word_delimiter_token_id) is int)

    @torch.inference_mode()
    def decode(raw,timed=False):
        clock={} if timed else None
        samples,count,rate,channels,width,little = pcm_frames(raw,timing=clock)
        octets = torch.frombuffer(samples,dtype=torch.uint8).reshape(-1,width)
        value = torch.zeros(octets.shape[0],dtype=torch.int64)
        for index in range(width):
            value |= octets[:,index].to(torch.int64) << (8*(index if little else width-1-index))
        half = 1 << (8*width-1)
        if width==1 and little:  # RIFF's 8-bit PCM is unsigned; AIFF is signed.
            value -= half
        else:
            value = torch.where(value>=half,value-2*half,value)
        signal = value.float().view(count,channels).mean(1)/half
        if signal.abs().max().item() < 0.001:
            raise ValueError("Silent recording")
        if rate != 16000:
            signal = torch.nn.functional.interpolate(signal[None,None,:],size=count*16000//rate,
                                                     mode="linear",align_corners=False)[0,0]
        inputs = features(signal.numpy(), sampling_rate=16000, return_tensors="pt")
        logits = model(**{name:tensor.to(device) for name,tensor in inputs.items()}).logits
        if not torch.isfinite(logits).all():
            raise ValueError("Nonfinite output")
        predicted=logits.argmax(-1).cpu()[0]
        if timed:
            if not timed_supported:
                raise ValueError("Caption offsets unavailable")
            decoded=decode_frames(tokenizer,predicted.tolist(),True)
            offsets=decoded.word_offsets
            if not isinstance(offsets,list) or not 1<=len(offsets)<=512:
                raise ValueError("No usable timed transcript")
            duration=signal.numel()*1000//16000
            words=[]
            previous=0
            for word in offsets:
                start,end=word.get("start_offset"),word.get("end_offset")
                value=word.get("word")
                # Transformers computes offsets with NumPy cumulative sums.
                if any(isinstance(index, bool) or not isinstance(index, Integral) for index in (start, end)):
                    raise ValueError("Invalid model offsets")
                start, end = int(start), int(end)
                if (not previous<=start<end<=predicted.numel()
                    or not isinstance(value,str) or not value.strip() or not value.isprintable()
                    or len(value.encode())>240 or any(c in value for c in "<>&") or "-->" in value):
                    raise ValueError("Invalid model offsets")
                first=start*stride*1000//16000
                last=min(duration,end*stride*1000//16000)
                if first>=last:
                    raise ValueError("Offset outside decoded audio")
                words.append([first,last,value])
                previous=end
            language=getattr(tokenizer,"target_lang",None)
            if not isinstance(language,str) or not re.fullmatch(r"[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}",language):
                language=None
            result=json.dumps({"duration_ms":duration,"timing":"ctc-word-offsets","words":words,
                               "timeline_start_ms":clock.get("timeline_start_ms"),"language":language},
                              ensure_ascii=False,separators=(",",":")).encode()
            if len(result)>CAPTION_LIMIT:
                raise ValueError("Caption size")
            return result
        text = decode_frames(tokenizer,predicted.tolist(),False).strip()
        if not text or len(text.encode())>4096 or not text.isprintable():
            raise ValueError("No usable transcript")
        return text.encode()
    return digest.encode("ascii"), decode, manifest["model_id"], manifest["revision"], device, timed_supported


def resident_main():
    digest, decode, model_id, revision, device, timed_supported = recognizer()
    workspace=os.getenv("THINKFRAME_SPEECH_WORKSPACE","")
    if SOCKET.exists():
        if not stat.S_ISSOCK(SOCKET.lstat().st_mode):
            raise RuntimeError("Unexpected socket path")
        SOCKET.unlink()
    os.umask(0o077)
    with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as server:
        server.bind(str(SOCKET))
        server.listen(1)
        while True:
            conn,_ = server.accept()
            with conn:
                conn.settimeout(90)
                try:
                    with conn.makefile("rb") as stream:
                        identity=stream.read(64)
                        size=int.from_bytes(stream.read(4),"big")
                        if identity==STATUS and size==0:
                            status=json.dumps({"model":model_id,"revision":revision,
                                "digest":digest.decode("ascii"),"device":device,"workspace":workspace,"caption_offsets":timed_supported},separators=(",",":")).encode()
                            conn.sendall((0xffffffff).to_bytes(4,"big")+len(status).to_bytes(4,"big")+status)
                            continue
                        timed=bool(size&TIMED)
                        size=size&~TIMED
                        if identity!=digest or not 44<=size<=LIMIT or (timed and not timed_supported):
                            continue
                        raw = stream.read(size)
                        if len(raw) != size:
                            continue
                        result=decode(raw,timed=timed)
                        conn.sendall(len(result).to_bytes(4,"big")+result)
                except NoAudioError:
                    with __import__("contextlib").suppress(OSError):
                        conn.sendall(bytes(4))
                except Exception:
                    # No audio, transcript or model exception details in service logs.
                    with __import__("contextlib").suppress(OSError):
                        conn.sendall((0xffffffff).to_bytes(4,"big"))
                    continue


def _parent_death(parent):
    """Linux child containment without inheriting a loaded Torch runtime."""
    if type(parent) is not int or parent<1 or os.getppid()!=parent:
        raise RuntimeError("Speech supervisor is unavailable")
    library=ctypes.CDLL(None,use_errno=True)
    if library.prctl(1,signal.SIGKILL,0,0,0)!=0 or os.getppid()!=parent:
        raise RuntimeError("Speech parent-death protection unavailable")


def _cpu_limits(parent):
    _parent_death(parent)
    if os.getenv("THINKFRAME_SPEECH_DEVICE","cpu")!="cpu":
        raise RuntimeError("The supervised caption path is CPU-only")
    raw=os.getenv("THINKFRAME_SPEECH_CPU_MEMORY_MIB",str(CPU_MEMORY_MIB))
    if not re.fullmatch(r"[0-9]{3,4}",raw) or not 512<=int(raw)<=CPU_MEMORY_MIB:
        raise RuntimeError("Invalid speech process memory ceiling")
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    resource.setrlimit(resource.RLIMIT_FSIZE,(LIMIT,LIMIT))
    resource.setrlimit(resource.RLIMIT_NOFILE,(64,64))
    resource.setrlimit(resource.RLIMIT_CPU,(CPU_CHILD_SECONDS-10,CPU_CHILD_SECONDS))
    resource.setrlimit(resource.RLIMIT_AS,(int(raw)*1024**2,int(raw)*1024**2))
    # Set before importing Torch/NumPy. Parent and child never share a loaded
    # model or an inherited native thread pool.
    for name in ("OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","MKL_NUM_THREADS","NUMEXPR_NUM_THREADS"):
        os.environ[name]="2"


def _status(digest,model_id,revision,device,timed_supported):
    return {"model":model_id,"revision":revision,"digest":digest.decode("ascii"),
            "device":device,"workspace":os.environ["THINKFRAME_SPEECH_WORKSPACE"],
            "caption_offsets":timed_supported}


def _validate_status(value):
    if (not isinstance(value,dict)
            or set(value)!={"model","revision","digest","device","workspace","caption_offsets"}
            or value["digest"]!=os.getenv("THINKFRAME_SPEECH_DIGEST") or value["device"]!="cpu"
            or value["workspace"]!=os.getenv("THINKFRAME_SPEECH_WORKSPACE")
            or type(value["caption_offsets"]) is not bool
            or any(not isinstance(value[key],str) or not 1<=len(value[key])<=200
                   or not value[key].isprintable() for key in ("model","revision"))):
        raise ValueError("Speech child identity changed")
    return value


def cpu_child(mode,parent):
    _cpu_limits(parent)
    timed=False
    raw=None
    if mode=="recognize":
        message=sys.stdin.buffer.read(LIMIT+5)
        if len(message)<4:
            raise ValueError("Missing bounded speech input")
        flags=int.from_bytes(message[:4],"big")
        timed=bool(flags&TIMED)
        size=flags&~TIMED
        if not 44<=size<=LIMIT or len(message)!=size+4:
            raise ValueError("Invalid bounded speech input")
        raw=message[4:]
    elif mode!="probe":
        raise ValueError("Unknown supervised speech operation")
    digest,decode,model_id,revision,device,timed_supported=recognizer()
    status=_validate_status(_status(digest,model_id,revision,device,timed_supported))
    header=json.dumps(status,separators=(",",":"),ensure_ascii=False).encode("utf-8")
    if len(header)>STATUS_LIMIT or timed and not timed_supported:
        raise ValueError("Speech capability unavailable")
    result=b""
    if raw is not None:
        try:
            result=decode(raw,timed=timed)
        except NoAudioError:
            result=b""
    if not isinstance(result,bytes) or len(result)>(CAPTION_LIMIT if timed else 4096):
        raise ValueError("Speech output limit")
    # This private pipe frame is independently checked by the supervisor. The
    # existing public Unix-socket transcript/caption wire format is unchanged.
    sys.stdout.buffer.write(len(header).to_bytes(4,"big")+header+len(result).to_bytes(4,"big")+result)
    sys.stdout.buffer.flush()


def cpu_codec(parent,arguments):
    _parent_death(parent)
    if os.getenv("THINKFRAME_SPEECH_DEVICE","cpu")!="cpu" or not arguments or len(arguments)>64:
        raise ValueError("Invalid bounded codec invocation")
    resource.setrlimit(resource.RLIMIT_CPU,(CPU_CODEC_SECONDS-10,CPU_CODEC_SECONDS))
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    # Only the pinned imageio FFmpeg binary can be executed. Arguments originate
    # in compressed_pcm, not model output, file metadata or a client command.
    import imageio_ffmpeg
    executable=imageio_ffmpeg.get_ffmpeg_exe()
    os.execv(executable,[executable,*arguments])


async def _read_child_output(stream):
    result=bytearray()
    while part:=await stream.read(4096):
        if len(result)+len(part)>CHILD_OUTPUT_LIMIT:
            raise ValueError("Speech child output exceeded its IPC bound")
        result.extend(part)
    return bytes(result)


async def _release_child(proc):
    # Every descendant inherits this new process group. The supervisor is a
    # Linux subreaper, so an interrupted FFmpeg descendant is also collected.
    try:
        os.killpg(proc.pid,signal.SIGKILL)
    except ProcessLookupError:
        pass
    except OSError:
        return False
    try:
        async with asyncio.timeout(5):
            await proc.wait()
            while True:
                try:
                    while os.waitpid(-proc.pid,os.WNOHANG)[0]:
                        pass
                except ChildProcessError:
                    pass
                try:
                    os.killpg(proc.pid,0)
                except ProcessLookupError:
                    return True
                await asyncio.sleep(0.02)
    except (TimeoutError,OSError):
        return False


class CPURecognizer:
    def __init__(self):
        self.slot=asyncio.Lock()
        self.status=None
        key_path=os.getenv('THINKFRAME_SPEECH_SUPERVISOR_RECEIPT_KEY_FILE')
        self.authority=SpeechAuthority(key_path) if key_path else None
        self.poisoned=False
        self.connections=set()
        self.pending_cleanup=set()

    def uncertain_spawn(self, spawning, on_release, reason):
        # A cancelled subprocess creation may already have crossed exec. Keep
        # the service unavailable and collect that exact process when creation
        # resolves; never issue a replacement inference from this supervisor.
        self.poisoned=True

        async def collect():
            try:
                proc=await asyncio.shield(spawning)
            except (OSError,ValueError,RuntimeError,asyncio.CancelledError):
                return
            if await _release_child(proc) and on_release is not None:
                on_release(None, reason)

        cleanup=asyncio.create_task(collect())
        self.pending_cleanup.add(cleanup)
        cleanup.add_done_callback(self.pending_cleanup.discard)

    async def child(self,mode,message=b"",closed=None,on_release=None,seconds=CPU_CHILD_WALL_SECONDS):
        proc=None
        exchange=None
        result=None
        completed=None
        reason = "process_error"
        try:
            spawning=asyncio.create_task(asyncio.create_subprocess_exec(sys.executable,__file__,mode,str(os.getpid()),
                stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,start_new_session=True,limit=4096))
            try:
                async with asyncio.timeout(5):
                    proc=await asyncio.shield(spawning)
            except TimeoutError:
                self.uncertain_spawn(spawning, on_release, "launch_timeout")
                raise
            except asyncio.CancelledError:
                self.uncertain_spawn(spawning, on_release, "supervisor_shutdown")
                raise

            async def transfer():
                proc.stdin.write(message)
                await proc.stdin.drain()
                proc.stdin.close()
                await proc.stdin.wait_closed()
                output=await _read_child_output(proc.stdout)
                await proc.wait()
                return output

            exchange=asyncio.create_task(transfer())
            waiting={exchange} if closed is None else {exchange,closed}
            done,_=await asyncio.wait(waiting,timeout=seconds,return_when=asyncio.FIRST_COMPLETED)
            if closed in done or exchange not in done:
                reason = "peer_disconnected" if closed in done else "execution_deadline"
                raise TimeoutError("Speech request interrupted")
            output=exchange.result()
            if proc.returncode!=0 or len(output)<8:
                raise ValueError("Speech child did not produce a receipt")
            header_size=int.from_bytes(output[:4],"big")
            if not 1<=header_size<=STATUS_LIMIT or len(output)<8+header_size:
                raise ValueError("Invalid child status frame")
            status=_validate_status(json.loads(output[4:4+header_size],object_pairs_hook=object_pairs))
            size=int.from_bytes(output[4+header_size:8+header_size],"big")
            result=output[8+header_size:]
            if size!=len(result) or size>CAPTION_LIMIT or mode=="probe" and size:
                raise ValueError("Invalid child payload frame")
            if self.status is not None and status!=self.status:
                raise ValueError("Speech artifact identity changed")
            completed=result
            return status,result
        except asyncio.CancelledError:
            reason = "supervisor_shutdown"
            raise
        finally:
            try:
                if proc is not None:
                    async def collect():
                        released = await _release_child(proc)
                        if not released:
                            self.poisoned = True
                        elif on_release is not None:
                            on_release(completed, reason)
                        return released

                    cleanup=asyncio.create_task(collect())
                    self.pending_cleanup.add(cleanup)
                    cleanup.add_done_callback(self.pending_cleanup.discard)
                    try:
                        released=await asyncio.shield(cleanup)
                    except asyncio.CancelledError:
                        await asyncio.shield(cleanup)
                        raise
                    if not released:
                        # No new readiness or execution is advertised when a
                        # killed process group has not disappeared and reaped.
                        self.poisoned=True
                        raise RuntimeError("Speech process release is unresolved")
            finally:
                if exchange is not None:
                    exchange.cancel()
                    await asyncio.gather(exchange,return_exceptions=True)

    async def connection(self,reader,writer):
        task=asyncio.current_task()
        if len(self.connections)>=3:
            writer.close()
            return
        self.connections.add(task)
        closed=None
        try:
            async with asyncio.timeout(5):
                identity=await reader.readexactly(64)
                flags=int.from_bytes(await reader.readexactly(4),"big")
            if self.poisoned or self.slot.locked():
                raise ValueError("Speech worker is unavailable")
            if identity==STATUS and flags==0:
                status=json.dumps({**self.status,"delegated_receipts_v1":self.authority is not None,
                    "signed_admission_v1":self.authority is not None},separators=(",",":"),ensure_ascii=False).encode()
                writer.write((0xffffffff).to_bytes(4,"big")+len(status).to_bytes(4,"big")+status)
                async with asyncio.timeout(5):
                    await writer.drain()
                return
            binding=None
            if identity in (DELEGATED,SEAL):
                if self.authority is None or not 1<=flags<=8192:
                    raise ValueError("Delegated speech authority unavailable")
                async with asyncio.timeout(5):
                    binding=json.loads(await reader.readexactly(flags),object_pairs_hook=object_pairs)
                    if identity==SEAL:
                        # Only the independent supervisor can establish that
                        # this dispatch did not consume its invocation slot.
                        self.authority.admit(binding,self.status)
                        self.authority.release(binding, None, None, "sealed_before_start")
                        writer.write(bytes(4))
                        await writer.drain()
                        return
                    flags=int.from_bytes(await reader.readexactly(4),"big")
                identity=binding["allocation"]["speech"]["digest"].encode("ascii")
            timed=bool(flags&TIMED)
            size=flags&~TIMED
            if (identity!=self.status["digest"].encode("ascii") or not 44<=size<=LIMIT
                    or timed and self.status["caption_offsets"] is not True):
                raise ValueError("Speech request identity changed")
            async with self.slot:
                async with asyncio.timeout(5):
                    raw=await reader.readexactly(size)
                closed=asyncio.create_task(reader.read(1))
                on_release=None
                seconds=CPU_CHILD_WALL_SECONDS
                if binding is not None:
                    deadline,input_sha=self.authority.admit(binding,self.status,raw)
                    seconds=min(seconds,(deadline-datetime.now(timezone.utc)).total_seconds()-5)
                    if seconds<=0:
                        self.authority.release(binding, None, None, "deadline_before_start")
                        raise TimeoutError("Delegated speech deadline elapsed")
                    process_started = monotonic()

                    def on_release(result, reason):
                        observed_ms = int((monotonic() - process_started) * 1000)
                        self.authority.release(binding, input_sha, result, reason, observed_ms)
                _,result=await self.child("recognize",flags.to_bytes(4,"big")+raw,closed,
                                          on_release=on_release,seconds=seconds)
                if self.poisoned or len(result)>(CAPTION_LIMIT if timed else 4096):
                    raise ValueError("Speech output unavailable")
                # child() returns only after the child and its descendants have
                # been reaped. The broker can now trust a complete response as
                # process-release evidence; disconnects still prove nothing.
                writer.write(len(result).to_bytes(4,"big")+result)
                async with asyncio.timeout(5):
                    await writer.drain()
        except (OSError,TimeoutError,ValueError,RuntimeError,TypeError,KeyError,RecursionError,asyncio.IncompleteReadError):
            with contextlib.suppress(OSError,TimeoutError):
                writer.write((0xffffffff).to_bytes(4,"big"))
                async with asyncio.timeout(2):
                    await writer.drain()
        finally:
            if closed is not None:
                closed.cancel()
                await asyncio.gather(closed,return_exceptions=True)
            writer.close()
            self.connections.discard(task)


async def supervised_cpu():
    if (not re.fullmatch(r"[a-f0-9]{64}",os.getenv("THINKFRAME_SPEECH_DIGEST",""))
            or not re.fullmatch(r"[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}",
                                os.getenv("THINKFRAME_SPEECH_WORKSPACE",""))):
        raise RuntimeError("Exact speech artifact and workspace are required")
    library=ctypes.CDLL(None,use_errno=True)
    if library.prctl(36,1,0,0,0)!=0:
        raise RuntimeError("Speech child reaping is unavailable")
    engine=CPURecognizer()
    # Full artifact/model loading is probed in the same bounded child profile.
    # The supervisor never retains model weights or forks a loaded Torch runtime.
    engine.status,_=await engine.child("probe")
    if SOCKET.exists():
        if not stat.S_ISSOCK(SOCKET.lstat().st_mode):
            raise RuntimeError("Unexpected socket path")
        SOCKET.unlink()
    os.umask(0o077)
    server=await asyncio.start_unix_server(engine.connection,str(SOCKET),backlog=1,limit=4096)
    stop=asyncio.Event()
    loop=asyncio.get_running_loop()
    for number in (signal.SIGTERM,signal.SIGINT):
        loop.add_signal_handler(number,stop.set)
    try:
        async with server:
            await stop.wait()
    finally:
        server.close()
        await server.wait_closed()
        active=list(engine.connections)
        for task in active:
            task.cancel()
        await asyncio.gather(*active,return_exceptions=True)
        if engine.pending_cleanup:
            # Parent-death fencing remains active if the kernel has not
            # completed process creation/reaping within shutdown's grace.
            await asyncio.wait(engine.pending_cleanup,timeout=5)


if __name__=="__main__":
    if len(sys.argv)>=3 and sys.argv[1] in {"probe","recognize","codec"}:
        parent=int(sys.argv[2])
        if sys.argv[1]=="codec":
            cpu_codec(parent,sys.argv[3:])
        elif len(sys.argv)==3:
            cpu_child(sys.argv[1],parent)
        else:
            raise SystemExit("Invalid supervised operation")
    elif len(sys.argv)==1 and os.getenv("THINKFRAME_SPEECH_DEVICE","cpu")=="cpu":
        asyncio.run(supervised_cpu())
    elif len(sys.argv)==1:
        resident_main()
    else:
        raise SystemExit("Invalid speech service arguments")

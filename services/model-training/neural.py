"""One disconnected, ephemeral PyTorch process per approved private generation."""
import asyncio
import media_codec
import io
import json
import os
from pathlib import Path
import resource
import signal
import re
import socket
import stat
import subprocess
import sys
import tempfile
import wave
from time import monotonic
from datetime import datetime, timezone
from neural_receipts import ReceiptAuthority, MARKER, MAX_BINDING
from speech_receipts import DELEGATED, SEAL

from admission import admit_cuda
from neural_process import NeuralProcess, REAP_SECONDS, enable_subreaper, parent_death
from pcm_caption import OUTPUT as PCM_OUTPUT
from provenance import NAME, MAX_MODEL, approved_model, bounded_text, digest, object_pairs, read_manifest

SOCKET=Path("/run/thinkframe/neural/generator.sock")
LIMIT=524288


def execution_contract(route,prompt):
    """Independent wire-contract check for the operations implemented here.

    This describes fixed local generation parameters, not an execution grant.
    The broker owns authorization; this disconnected process rejects any
    reviewed contract that differs from its actual processor implementation.
    """
    family=route["family"]
    captions={"speech-caption-srt","speech-caption-vtt"}
    sources={"blip-vqa","video-understanding","stable-edit","image-filter","audio-filter",
             "video-frame","video-clip",*captions}
    presets={"image-filter","audio-filter","video-frame","video-clip",*captions}
    mime={"image-filter":"image/png","audio-filter":"audio/wav","video-clip":"video/mp4",
          "video-frame":"image/png","stable-edit":"image/png","blip-vqa":"text/plain",
          "video-understanding":"text/plain","stable-diffusion":"image/png","vits":"audio/wav",
          "musicgen":"audio/wav","text-to-video":"video/mp4",
          "speech-caption-srt":"application/x-subrip","speech-caption-vtt":"text/vtt"}
    parameters={
        "stable-diffusion":{"width":320,"height":320,"steps":20,"safety_checker":True},
        "stable-edit":{"width":320,"height":320,"steps":20,"strength":0.55,"safety_checker":True},
        "text-to-video":{"width":192,"height":192,"steps":16,"frames":8,"fps":4},
        "vits":{"input_tokens":160,"duration_ms":8000,"samples":260000,
                "minimum_sample_rate":8000,"maximum_sample_rate":48000,"channels":1,"pcm_bits":16},
        "musicgen":{"input_tokens":160,"duration_ms":8000,"samples":260000,
                    "minimum_sample_rate":8000,"maximum_sample_rate":48000,"channels":1,
                    "pcm_bits":16,"new_tokens":100,"sample":True},
        "blip-vqa":{"input_tokens":128,"new_tokens":40,"sample":False,"source_pixels":4194304,
                    "frames":6,"frame_width":384,"frame_height":384,"video_ms":6000},
        "video-understanding":{"input_tokens":128,"new_tokens":40,"sample":False,
                               "source_pixels":4194304,"frames":6,"frame_width":384,
                               "frame_height":384,"video_ms":6000,"audio_ms":20000,
                               "speech_words":512,"speech_cues":128},
        "image-filter":{"width":384,"height":384,"source_pixels":4194304},
        "audio-filter":{"sample_rate":16000,"channels":1,"pcm_bits":16,"duration_ms":10000},
        "video-frame":{"width":192,"height":192,"fps":8,"duration_ms":1000},
        "video-clip":{"width":192,"height":192,"fps":8,"duration_ms":6000},
        **{item:{"audio_ms":20000,"words":512,"cues":128,"timing":"ctc-word-offsets"} for item in captions},
    }[family]
    if family in ("video-frame","video-clip"):
        start,duration={"frame-0s":(0,1000),"frame-1s":(1000,1000),"frame-3s":(3000,1000),
                        "clip-0-3s":(0,3000),"clip-3-6s":(3000,3000),"clip-0-6s":(0,6000)}[prompt]
        parameters={**parameters,"start_ms":start,"duration_ms":duration,
                    "output_frames":1 if family=="video-frame" else duration*8//1000}
    elif family=="audio-filter" and prompt=="clip-0-3s":
        parameters={**parameters,"duration_ms":3000}
    return {
        "schema":"thinkframe.neural-execution.v1","family":family,
        "operation":prompt if family in presets else family,
        "memory_mib":route["memory_mib"],"source_bytes":4194304 if family in sources else 0,
        "caption_bytes":65536 if family=="video-understanding" else 0,
        "output_bytes":16384 if family in captions else
                       8192 if family in ("blip-vqa","video-understanding") else LIMIT,
        "output_mime":mime[family],"wall_seconds":230,"cpu_seconds":440,"parameters":parameters,
    }


def approved_pipeline(root,manifest_path,expected,family):
    manifest=read_manifest(manifest_path,expected)
    if set(manifest)!={"model_id","revision","license","license_review","artifacts"} or not all(
            bounded_text(manifest[k]) for k in ("model_id","revision","license","license_review")):
        raise ValueError()
    entries=manifest["artifacts"]
    if root.is_symlink() or not root.is_dir() or not isinstance(entries,dict) or not 1<=len(entries)<=128:
        raise ValueError()
    remaining=MAX_MODEL
    seen=set()
    for path in root.rglob("*"):
        rel=path.relative_to(root)
        if path.is_symlink() or len(rel.parts)>2 or not all(NAME.fullmatch(p) for p in rel.parts):
            raise ValueError()
        if path.is_dir():
            continue
        if path.suffix not in (".json",".txt",".safetensors",".model",".md"):
            raise ValueError()
        actual,size=digest(path,remaining)
        if entries.get(str(rel))!=actual:
            raise ValueError()
        remaining-=size
        seen.add(str(rel))
    if seen!=set(entries) or "model_index.json" not in entries:
        raise ValueError()
    index=json.loads((root/"model_index.json").read_text(),object_pairs_hook=object_pairs)
    expected_class="StableDiffusionPipeline" if family in ("stable-diffusion","stable-edit") else "TextToVideoSDPipeline"
    if index.get("_class_name")!=expected_class:
        raise ValueError()
    components=["unet","vae","text_encoder"]
    if family in ("stable-diffusion","stable-edit"):
        components.append("safety_checker")
    if not all(any(n.startswith(k+"/") and n.endswith(".safetensors") for n in seen) for k in components):
        raise ValueError()
    return manifest


def synthesize(torch,root,family,device,prompt):
    from transformers import AutoTokenizer, MusicgenForConditionalGeneration, VitsModel
    tokenizer=AutoTokenizer.from_pretrained(root,local_files_only=True,trust_remote_code=False)
    tokens=tokenizer(prompt,return_tensors="pt",truncation=False)
    if tokens.input_ids.shape[-1]>160:
        raise ValueError()
    inputs={k:v.to(device) for k,v in tokens.items() if k in ("input_ids","attention_mask")}
    cls=VitsModel if family=="vits" else MusicgenForConditionalGeneration
    model=cls.from_pretrained(root,local_files_only=True,use_safetensors=True).eval().to(device)
    if family=="vits":
        audio=model(**inputs).waveform[0]
        rate=model.config.sampling_rate
    else:
        audio=model.generate(**inputs,max_new_tokens=100,do_sample=True)[0].mean(dim=0)
        rate=model.config.audio_encoder.sampling_rate
    if (not 8000<=rate<=48000 or audio.ndim!=1 or not 1<=audio.numel()<=min(rate*8,260000)
            or not torch.isfinite(audio).all()):
        raise ValueError()
    pcm=(audio.detach().float().cpu().clamp(-1,1)*32767).round().numpy().astype("<i2").tobytes()
    buf=io.BytesIO()
    with wave.open(buf,"wb") as writer:
        writer.setnchannels(1)
        writer.setframerate(rate)
        writer.setsampwidth(2)
        writer.writeframes(pcm)
    return buf.getvalue()


def render(torch,root,family,device,prompt,seed,source):
    from diffusers import StableDiffusionPipeline, StableDiffusionImg2ImgPipeline, TextToVideoSDPipeline
    cls=StableDiffusionPipeline if family in ("stable-diffusion","stable-edit") else TextToVideoSDPipeline
    pipeline=cls.from_pretrained(str(root),local_files_only=True,use_safetensors=True,
        torch_dtype=torch.float16 if device=="cuda" else torch.float32).to(device)
    pipeline.set_progress_bar_config(disable=True)
    if len(pipeline.tokenizer(prompt,truncation=False).input_ids)>pipeline.text_encoder.config.max_position_embeddings:
        raise ValueError()
    generator=torch.Generator(device=device).manual_seed(seed)
    if family in ("stable-diffusion","stable-edit"):
        if pipeline.safety_checker is None:
            raise ValueError()
        if family=="stable-edit":
            from PIL import ImageOps
            image=media_codec.still(source["mime"],media_codec.source_bytes(source))
            pipeline=StableDiffusionImg2ImgPipeline(**pipeline.components)
            result=pipeline(prompt=prompt,image=ImageOps.fit(image,(320,320)),strength=0.55,
                            num_inference_steps=20,generator=generator)
        else:
            result=pipeline(prompt=prompt,width=320,height=320,num_inference_steps=20,generator=generator)
        if result.nsfw_content_detected!=[False] or result.images[0].size!=(320,320):
            raise ValueError()
        buf=io.BytesIO()
        result.images[0].convert("RGB").save(buf,format="PNG")
        return buf.getvalue()
    frames=pipeline(prompt=prompt,width=192,height=192,num_frames=8,num_inference_steps=16,
                    generator=generator,output_type="pil").frames[0]
    if len(frames)!=8 or any(frame.size!=(192,192) for frame in frames):
        raise ValueError()
    return write_video(frames,4)


def write_video(frames,fps):
    import imageio_ffmpeg
    with tempfile.TemporaryDirectory() as tmp:
        target=Path(tmp)/"clip.mp4"
        # Keep the pinned encoder in the supervised process group.
        raw = b"".join(frame.convert("RGB").tobytes() for frame in frames)
        subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), "-v", "error", "-nostdin", "-f", "rawvideo",
                        "-pix_fmt", "rgb24", "-s", "192x192", "-r", str(fps), "-i", "pipe:0",
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-threads", "1", "-an", str(target)],
                       input=raw, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       check=True, timeout=25)
        with target.open("rb") as stream:
            data=stream.read(LIMIT+1)
        if data[4:8]!=b"ftyp" or b"moov" not in data:
            raise ValueError()
        return data


def visual_frames(mime,raw):
    from PIL import Image
    if mime in ("video/mp4","video/quicktime","video/webm","video/x-matroska"):
        if mime in ("video/mp4","video/quicktime") and raw[4:8]!=b"ftyp":
            raise ValueError()
        if mime in ("video/webm","video/x-matroska") and not raw.startswith(b"\x1aE\xdf\xa3"):
            raise ValueError()
        for stamp,pixels in media_codec.timestamped_video(raw,mime):
            yield stamp,Image.frombytes("RGB",(384,384),pixels)
    else:
        fmt={"image/png":"PNG","image/jpeg":"JPEG","image/bmp":"BMP","image/webp":"WEBP"}[mime]
        with Image.open(io.BytesIO(raw),formats=[fmt]) as source:
            if source.width*source.height>4194304 or getattr(source,"n_frames",1)!=1:
                raise ValueError()
            yield None,source.convert("RGB")


def _socket_read(sock,size):
    data=bytearray()
    while len(data)<size:
        chunk=sock.recv(size-len(data))
        if not chunk:
            raise ValueError("Speech service closed")
        data.extend(chunk)
    return bytes(data)


def speech_status():
    try:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as client:
            client.settimeout(2)
            client.connect("/run/thinkframe/speech/recognizer.sock")
            client.sendall(b"STATUS".ljust(64,b"\0")+bytes(4))
            marker=_socket_read(client,4)
            if marker!=b"\xff\xff\xff\xff":
                return None
            length=int.from_bytes(_socket_read(client,4),"big")
            if not 1<=length<=1024:
                return None
            value=json.loads(_socket_read(client,length))
            if (not isinstance(value,dict) or set(value)!={"model","revision","digest","device","workspace","caption_offsets","delegated_receipts_v1","signed_admission_v1"}
                    or not re.fullmatch(r"[a-f0-9]{64}",value["digest"])
                    or value.get("delegated_receipts_v1") is not True or value.get("signed_admission_v1") is not True
                    or value["device"] not in ("cpu","cuda") or type(value["caption_offsets"]) is not bool):
                return None
            return value
    except (OSError,ValueError,TimeoutError,UnicodeError,RecursionError,TypeError):
        return None


CAPTION_FAMILIES={"speech-caption-srt","speech-caption-vtt"}


def speech_matches(route,status,*,timed=False):
    if not isinstance(status,dict):
        return False
    if route["family"] in CAPTION_FAMILIES:
        expected=(route["model"],route["revision"],route["digest"],"cpu",route["workspace"])
    else:
        expected=(route["speech_model"],route["speech_revision"],route["speech_digest"],route["speech_device"],route["workspace"])
    return ((status["model"],status["revision"],status["digest"],status["device"],status["workspace"])==expected
            and (not timed or status["caption_offsets"] is True))


def transcribe_video(route,source,timed=False):
    import base64
    import hashlib
    raw=base64.b64decode(source["data"],validate=True)
    if (not 44<=len(raw)<=4194304 or hashlib.sha256(raw).hexdigest()!=source["sha256"]
            or not re.fullmatch("[a-f0-9]{64}",source["token"])):
        raise ValueError()
    if not speech_matches(route,speech_status(),timed=timed):
        raise ValueError("Speech identity or timing capability changed")
    identity=route["digest"] if route["family"] in CAPTION_FAMILIES else route["speech_digest"]
    with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as client:
        client.settimeout(90)
        client.connect("/run/thinkframe/speech/recognizer.sock")
        binding=os.environ.get("THINKFRAME_DELEGATED_SPEECH_BINDING","").encode("ascii")
        if not 1<=len(binding)<=8192:
            raise ValueError("Bound delegated speech invocation required")
        client.sendall(DELEGATED+len(binding).to_bytes(4,"big")+binding+
                       (len(raw)|(1<<31 if timed else 0)).to_bytes(4,"big")+raw)
        size=int.from_bytes(_socket_read(client,4),"big")
        if size==0:
            return None
        if not 1<=size<=(16384 if timed else 4096):
            raise ValueError()
        result=_socket_read(client,size).decode("utf-8")
    if timed:
        return json.loads(result,object_pairs_hook=object_pairs)
    result=" ".join(result.split())
    if not bounded_text(result,4096):
        raise ValueError()
    return result


def caption_cues(timing):
    """Group real CTC word offsets into non-overlapping cues, never invent times."""
    if (not isinstance(timing,dict) or not {"duration_ms","timing","words"}<=set(timing)
        or set(timing)-{"duration_ms","timing","words","timeline_start_ms","language"}
        or timing["timing"]!="ctc-word-offsets" or type(timing["duration_ms"]) is not int
        or not 1<=timing["duration_ms"]<=20000 or not isinstance(timing["words"],list)
        or not 1<=len(timing["words"])<=512):
        raise ValueError("Invalid caption timing")
    language=timing.get("language")
    if language is not None and (not isinstance(language,str) or not re.fullmatch(r"[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}",language)):
        raise ValueError("Invalid speech language metadata")
    origin=timing.get("timeline_start_ms")
    if origin is not None and (type(origin) is not int or abs(origin)>86400000):
        raise ValueError("Invalid audio clock")
    cues=[]
    previous=0
    for item in timing["words"]:
        if not isinstance(item,list) or len(item)!=3:
            raise ValueError()
        start,end,word=item
        if (type(start) is not int or type(end) is not int
            or not previous<=start<end<=timing["duration_ms"]
            or not bounded_text(word,240) or any(c in word for c in "<>&") or "-->" in word):
            raise ValueError("Invalid caption offset")
        if (cues and start-cues[-1][1]<=1500 and end-cues[-1][0]<=6000
            and len(cues[-1][2]+" "+word)<=96):
            cues[-1][1]=end
            cues[-1][2]+=" "+word
        else:
            cues.append([start,end,word])
        previous=end
    if not 1<=len(cues)<=128:
        raise ValueError("Too many cues")
    return cues


def caption_artifact(timing,family):
    cues=caption_cues(timing)
    vtt=family=="speech-caption-vtt"
    def stamp(ms):
        seconds,millis=divmod(ms,1000)
        minutes,seconds=divmod(seconds,60)
        hours,minutes=divmod(minutes,60)
        return f"{hours:02d}:{minutes:02d}:{seconds:02d}{'.' if vtt else ','}{millis:03d}"
    lines=["WEBVTT","","NOTE CTC-derived offsets relative to decoded audio; not verified subtitles.",""] if vtt else []
    if vtt and timing.get("language"):
        lines.extend(["NOTE Model tokenizer language: "+timing["language"],""])
    for index,(start,end,words) in enumerate(cues,1):
        if not vtt:
            lines.append(str(index))
        lines.extend([stamp(start)+" --> "+stamp(end),words,""])
    result="\n".join(lines).encode("utf-8")
    # The existing artifact envelope has a 44-byte minimum. Trailing blank
    # lines are valid caption whitespace and do not alter any cue or timestamp.
    if len(result)<44:
        result+=b"\n"*(44-len(result))
    if len(result)>16384:
        raise ValueError("Caption size")
    return result


def understand(root,device,question,source,captions=None,transcript=None,speech_digest=None):
    import base64
    import hashlib
    from transformers import BlipForQuestionAnswering, BlipProcessor
    raw=base64.b64decode(source["data"],validate=True)
    if (not 44<=len(raw)<=4194304 or hashlib.sha256(raw).hexdigest()!=source["sha256"]
            or not re.fullmatch("[a-f0-9]{64}",source["token"])):
        raise ValueError()
    processor=BlipProcessor.from_pretrained(root,local_files_only=True)
    model=BlipForQuestionAnswering.from_pretrained(root,local_files_only=True,use_safetensors=True).eval().to(device)
    lines=["Source "+source["token"],"SHA-256 "+source["sha256"],"Question "+question]
    frame_answers=[]
    is_video=source["mime"].startswith("video/")
    first_stamp=None
    timed=transcript if isinstance(transcript,dict) else None
    speech_cues=caption_cues(timed) if timed is not None else []
    origin=timed.get("timeline_start_ms") if timed is not None else None
    sidecar_cues=media_codec.subtitle_cues(captions) if captions is not None else []
    def excerpt(value,maximum):
        if len(value.encode())<=maximum:
            return value
        return value.encode()[:maximum-3].decode("utf-8",errors="ignore")+"..."
    for index,(stamp,frame) in enumerate(visual_frames(source["mime"],raw)):
        batch=processor(images=frame,text=question,return_tensors="pt")
        if batch.input_ids.shape[-1]>128:
            raise ValueError()
        ids=model.generate(pixel_values=batch.pixel_values.to(device),input_ids=batch.input_ids.to(device),
                           attention_mask=batch.attention_mask.to(device),max_new_tokens=40,do_sample=False)
        answer=" ".join(processor.decode(ids[0],skip_special_tokens=True).split())
        if not bounded_text(answer,384):
            raise ValueError()
        if stamp is None:
            lines.append("Image · "+answer)
        else:
            if first_stamp is None:
                first_stamp=stamp
            relative=stamp-first_stamp
            lines.append(f"Sample {index+1} · decoded video PTS {stamp}ms · +{relative}ms: "+answer)
            if origin is not None:
                # Same-container copied timestamps and validated contiguous PCM.
                # Associate only offsets overlapping a measured +/-500ms window.
                related=[word for a,b,word in speech_cues if a+origin<=stamp+500 and b+origin>=stamp-500]
                if related:
                    lines.append("  CTC cue overlapping sample window: "+excerpt(" ".join(related),120))
            if sidecar_cues:
                related=[word for a,b,word in sidecar_cues if a<=relative<b]
                if related:
                    lines.append("  Sidecar cue at relative frame time (alignment unverified): "+excerpt(" ".join(related),120))
        frame_answers.append((stamp,answer))
    if is_video and frame_answers:
        intervals=[]
        for stamp,answer in frame_answers:
            if intervals and intervals[-1][2]==answer:
                intervals[-1][1]=stamp
            else:
                intervals.append([stamp,stamp,answer])
        lines.append("Ordered sampled observations; not scene boundaries or continuous comprehension.")
        lines.append("Sample ranges with repeated answers: "+", ".join(f"{a}-{b}ms" for a,b,_ in intervals if a!=b)
                     if any(a!=b for a,b,_ in intervals) else "No identical consecutive sampled answers.")
    if len(lines)==3:
        raise ValueError()
    if timed is not None:
        lines.append("Audio transcript (CTC offsets relative to decoded audio; model "+str(speech_digest)+")")
        if timed.get("language"):
            lines.append("Model tokenizer language: "+timed["language"])
        lines.append("Audio container PTS alignment: "+(str(origin)+"ms origin, contiguous PCM" if origin is not None else "unavailable"))
        lines.append(excerpt("\n".join(f"[{a}-{b}ms] {word}" for a,b,word in speech_cues),1700))
    elif transcript is not None:
        lines.extend(["Audio transcript (untimed; local speech model "+str(speech_digest)+"):",excerpt(transcript,1700)])
    elif speech_digest is not None:
        lines.append("Audio: no decodable audio stream in the bounded source.")
    if captions is not None:
        caption_text=media_codec.parse_subtitles(captions)
        lines.extend(["Sidecar captions "+captions["token"]+" · SHA-256 "+captions["sha256"],excerpt(caption_text,800)])
    result="\n".join(lines).encode("utf-8")
    if len(result)>8192:
        raise ValueError()
    return result


def compute(*, pcm=False):
    resource.setrlimit(resource.RLIMIT_FSIZE,(LIMIT,LIMIT))
    resource.setrlimit(resource.RLIMIT_CPU,(19,20) if pcm else (420,440))
    payload=json.loads(sys.stdin.buffer.read(5700001),object_pairs_hook=object_pairs)
    if not isinstance(payload,dict) or not {"route","seed","prompt"}<=set(payload) or set(payload)-{"route","seed","prompt","vision","captions","execution_contract"}:
        raise ValueError()
    route,seed,prompt=payload["route"],payload["seed"],payload["prompt"]
    if "captions" in payload and route["family"]!="video-understanding":
        raise ValueError()
    path=Path("/run/thinkframe/neural.json")
    expected=os.environ["THINKFRAME_NEURAL_REGISTRY_SHA256"]
    if (digest(path,32768)[0]!=expected or route not in json.loads(path.read_bytes(),object_pairs_hook=object_pairs)
            or type(seed) is not int or not 0<=seed<=2147483647 or not bounded_text(prompt,512)
            or len(prompt.encode())>512):
        raise ValueError()
    if pcm:
        from pcm_caption import execution_contract as pcm_contract
        if prompt!="captions-pcm" or seed!=0 or "captions" in payload or "execution_contract" not in payload:
            raise ValueError("Independent PCM caption contract required")
        contract=pcm_contract(route,payload["vision"])
    elif prompt=="captions-pcm":
        raise ValueError("Bounded PCM supervisor required")
    elif route["family"]=="video-understanding" and prompt=="video-intervals":
        from video_intervals import execution_contract as interval_contract
        if seed!=0 or "captions" in payload or not isinstance(payload.get("execution_contract"),dict):
            raise ValueError("Independent video interval review required")
        contract=interval_contract(route,payload["vision"],payload["execution_contract"].get("interval"))
    else:
        contract=execution_contract(route,prompt)
    if "execution_contract" in payload and json.dumps(payload["execution_contract"],sort_keys=True,
            separators=(",",":"),allow_nan=False)!=json.dumps(contract,sort_keys=True,separators=(",",":"),allow_nan=False):
        raise ValueError("Reviewed media execution contract changed")
    identity=route["device"]
    if identity!=os.getenv("THINKFRAME_GPU_UUID","cpu"):
        raise ValueError()
    device="cpu" if identity=="cpu" else "cuda"
    memory=route["memory_mib"]
    if type(memory) is not int or not 512<=memory<=32768:
        raise ValueError()
    if device=="cpu":
        bound=memory*1024**2
        resource.setrlimit(resource.RLIMIT_AS,(bound,bound))
    family=route["family"]
    if family=="video-understanding":
        # Keep the earlier 440-second media computation envelope when work is
        # delegated to the independently bounded CPU recognizer/decoder.
        resource.setrlimit(resource.RLIMIT_CPU,(210,220))
    model=route["digest"]
    if len(model)!=64 or any(c not in "0123456789abcdef" for c in model):
        raise ValueError()
    if family in CAPTION_FAMILIES:
        if device!="cpu" or prompt!=("captions-pcm" if pcm else "captions") or seed!=0:
            raise ValueError("Invalid caption operation")
        # The independently supervised CPU recognizer admits 160 CPU seconds
        # and its optional decoder 60. Keep this generation child at 220 so the
        # existing 440-second computation ceiling is not expanded by delegation.
        if not pcm:
            resource.setrlimit(resource.RLIMIT_CPU,(210,220))
        sys.stdout.buffer.write(caption_artifact(transcribe_video(route,payload["vision"],timed=True),family))
        return
    if family in media_codec.FAMILIES:
        if not media_codec.mounted(route) or seed!=0:
            raise ValueError()
        data=media_codec.transform(family,prompt,payload["vision"],write_video)
        if not 44<=len(data)<=contract["output_bytes"]:
            raise ValueError()
        sys.stdout.buffer.write(data)
        return
    root=Path("/models")/model
    manifest=Path("/manifests")/(model+".json")
    if family in ("vits","musicgen","blip-vqa","video-understanding"):
        proof=approved_model(root,manifest,model)
    elif family in ("stable-diffusion","stable-edit","text-to-video"):
        proof=approved_pipeline(root,manifest,model,family)
    else:
        raise ValueError()
    if (proof["model_id"],proof["revision"])!=(route["model"],route["revision"]):
        raise ValueError()
    import torch
    torch.set_num_threads(2)
    if device=="cuda":
        try:
            admit_cuda(torch,memory,maximum_mib=min(32768,int(os.getenv("THINKFRAME_NEURAL_GPU_MAX_MIB","32768"))),headroom_mib=512,require_lock=True)
        except RuntimeError:
            sys.exit(75)
    torch.manual_seed(seed)
    with torch.inference_mode():
        if family=="blip-vqa":
            data=understand(root,device,prompt,payload["vision"])
        elif family=="video-understanding":
            status=speech_status()
            if not speech_matches(route,status,timed=prompt=="video-intervals"):
                raise ValueError("Speech identity changed")
            if prompt=="video-intervals":
                from video_intervals import understand_interval
                data=understand_interval(root,device,route,payload["vision"],contract,transcribe_video,caption_cues)
            else:
                transcript=transcribe_video(route,payload["vision"],timed=status["caption_offsets"])
                data=understand(root,device,prompt,payload["vision"],payload.get("captions"),transcript,route["speech_digest"])
        elif family in ("vits","musicgen"):
            data=synthesize(torch,root,family,device,prompt)
        else:
            data=render(torch,root,family,device,prompt,seed,payload.get("vision"))
    if not 44<=len(data)<=contract["output_bytes"]:
        raise ValueError()
    sys.stdout.buffer.write(data)


def seal_unused_speech(binding):
    metadata=json.dumps(binding,ensure_ascii=True,allow_nan=False).encode("ascii")
    if not 1<=len(metadata)<=8192:
        return
    try:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as client:
            client.settimeout(1)
            client.connect("/run/thinkframe/speech/recognizer.sock")
            client.sendall(SEAL+len(metadata).to_bytes(4,"big")+metadata)
            _socket_read(client,4)
    except (OSError,ValueError):
        # An unavailable or still running speech supervisor proves nothing.
        pass


async def serve():
    enable_subreaper()
    process = NeuralProcess()
    authority = ReceiptAuthority() if os.environ.get("THINKFRAME_NEURAL_SUPERVISOR_RECEIPT_KEY_FILE") else None
    slot=asyncio.Lock()
    connections=set()
    async def request(reader,writer):
        connection=asyncio.current_task()
        if len(connections)>=3:
            writer.close()
            return
        connections.add(connection)
        started=monotonic()
        binding=None
        try:
            async with asyncio.timeout(5):
                length=int.from_bytes(await reader.readexactly(4),"big")
                if length==0 and process.poisoned:
                    writer.write(b'{"supervised_process_v1":true,"process_release":"uncertain"}\n')
                    await writer.drain()
                    return
                if process.poisoned:
                    return
                if length==0:
                    path=Path("/run/thinkframe/neural.json")
                    checksum=digest(path,32768)[0]
                    if checksum!=os.environ["THINKFRAME_NEURAL_REGISTRY_SHA256"]:
                        return
                    device=os.getenv("THINKFRAME_GPU_UUID","cpu")
                    speech=await asyncio.to_thread(speech_status)
                    mounted=[]
                    for item in json.loads(path.read_bytes(),object_pairs_hook=object_pairs):
                        key=item["digest"]
                        if item["family"] in media_codec.FAMILIES:
                            if device=="cpu" and media_codec.mounted(item):
                                mounted.append(key)
                            continue
                        if item["family"] in CAPTION_FAMILIES:
                            if device=="cpu" and item["device"]=="cpu" and speech_matches(item,speech,timed=True):
                                mounted.append(key)
                            continue
                        if item["family"]=="video-understanding" and (
                                speech is None or (speech["model"],speech["revision"],speech["digest"],speech["device"],speech["workspace"]) !=
                                (item.get("speech_model"),item.get("speech_revision"),item.get("speech_digest"),item.get("speech_device"),item.get("workspace"))):
                            continue
                        if (item["device"]==device and (device=="cpu" or
                                item["memory_mib"]<=int(os.getenv("THINKFRAME_NEURAL_GPU_MAX_MIB","32768")))
                            and len(key)==64 and all(c in "0123456789abcdef" for c in key)
                            and (Path("/models")/key).is_dir()
                            and (Path("/manifests")/(key+".json")).is_file()):
                            mounted.append(key)
                    writer.write(json.dumps(dict(registry=checksum,device=device,mounted=mounted,speech=speech,
                        video_intervals_ctc_v1=isinstance(speech,dict) and speech.get("caption_offsets") is True,
                        supervised_process_v1=True,signed_admission_v1=authority is not None,authenticated_checkpoint_receipts_v1=authority is not None,process_release="active" if slot.locked() else "idle",
                        pcm_stream_ctc_v2=device=="cpu" and isinstance(speech,dict)
                            and speech.get("device")=="cpu" and speech.get("caption_offsets") is True)).encode()+b"\n")
                    await writer.drain()
                    return
                if length==MARKER:
                    if authority is None:
                        return
                    binding_length=int.from_bytes(await reader.readexactly(4),"big")
                    if not 1<=binding_length<=MAX_BINDING:
                        return
                    binding=json.loads(await reader.readexactly(binding_length),object_pairs_hook=object_pairs)
                    length=int.from_bytes(await reader.readexactly(4),"big")
                if binding is None or not 1<=length<=5700000:
                    return
                raw=await reader.readexactly(length)
            if process.poisoned:
                return
            if slot.locked():
                writer.write((1).to_bytes(4,"big"))
                async with asyncio.timeout(2):
                    await writer.drain()
                return
            async with slot:
                selected=json.loads(raw,object_pairs_hook=object_pairs)
                if not isinstance(selected,dict):
                    return
                pcm=selected.get("prompt")=="captions-pcm"
                output_limit=PCM_OUTPUT if pcm else LIMIT
                window=100 if pcm else 230
                deadline=started+window-REAP_SECONDS
                on_release=None
                if binding is not None:
                    bound=authority.admit(binding,raw,selected)
                    deadline=min(deadline,monotonic()+(bound-datetime.now(timezone.utc)).total_seconds()-REAP_SECONDS)
                    process_started = monotonic()

                    def on_release(result, reason, reaped):
                        observed_ms = int((monotonic() - process_started) * 1000) if reaped else 0
                        authority.release(binding, result, output_limit, reason, reaped, observed_ms)
                        if binding["allocation"].get("speech") is not None:
                            seal_unused_speech(binding)
                code,output=await process.run(raw,reader,__file__,pcm=pcm,
                    deadline=deadline,output_limit=output_limit,on_release=on_release,
                    speech_binding=json.dumps(binding,ensure_ascii=True,allow_nan=False)
                    if binding["allocation"].get("speech") is not None else None)
                if code!=0 or not 44<=len(output)<=output_limit:
                    if pcm:
                        return
                    output=b"x" if code==75 else b""
                # A complete frame is written only after local process-group
                # collection. A disconnected worker receives no release proof.
                writer.write(len(output).to_bytes(4,"big")+output)
                async with asyncio.timeout(2):
                    await writer.drain()
        except (OSError,TimeoutError,ValueError,RuntimeError,TypeError,KeyError,RecursionError,asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()
            connections.discard(connection)

    os.umask(0o077)
    if SOCKET.exists():
        if not stat.S_ISSOCK(SOCKET.lstat().st_mode):
            raise RuntimeError("Unexpected neural socket path")
        SOCKET.unlink()
    server=await asyncio.start_unix_server(request,str(SOCKET),backlog=2,limit=4096)
    stop=asyncio.Event()
    loop=asyncio.get_running_loop()
    for number in (signal.SIGINT,signal.SIGTERM):
        loop.add_signal_handler(number,stop.set)
    try:
        async with server:
            await stop.wait()
    finally:
        active=list(connections)
        for task in active:
            task.cancel()
        await asyncio.gather(*active,return_exceptions=True)
        if process.pending_cleanup:
            await asyncio.wait(process.pending_cleanup,timeout=REAP_SECONDS)


if __name__=="__main__":
    if len(sys.argv)==3 and sys.argv[1] in {"compute","compute-pcm"}:
        parent_death(int(sys.argv[2]))
        compute(pcm=sys.argv[1]=="compute-pcm")
    elif len(sys.argv)==1:
        asyncio.run(serve())
    else:
        raise SystemExit("Invalid neural service arguments")

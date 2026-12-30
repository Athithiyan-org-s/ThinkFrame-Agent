"""Bounded CPU-only operations in the disconnected media child process."""
import base64
import hashlib
import html
import io
from fractions import Fraction
import re
from pathlib import Path
import subprocess
import wave

FAMILIES={"image-filter","video-frame","audio-filter","video-clip"}


def mounted(item):
    return (item["family"] in FAMILIES and item["device"]=="cpu" and item["model"]=="thinkframe-codec"
            and item["digest"]==hashlib.sha256(Path(__file__).read_bytes()).hexdigest())


def source_bytes(source):
    raw=base64.b64decode(source["data"],validate=True)
    if not 44<=len(raw)<=4194304 or hashlib.sha256(raw).hexdigest()!=source["sha256"]:
        raise ValueError()
    return raw


def still(mime,raw):
    from PIL import Image, ImageOps
    fmt={"image/png":"PNG","image/jpeg":"JPEG","image/bmp":"BMP","image/webp":"WEBP"}[mime]
    with Image.open(io.BytesIO(raw),formats=[fmt]) as frame:
        if frame.width*frame.height>4194304 or getattr(frame,"n_frames",1)!=1:
            raise ValueError()
        original=ImageOps.exif_transpose(frame).convert("RGBA")
        output=Image.new("RGB",original.size,"white")
        output.paste(original,mask=original.getchannel("A"))
        return output


def decode(raw,mime,video,filters):
    import imageio_ffmpeg
    mux={"audio/wav":"wav","audio/mpeg":"mp3","audio/aiff":"aiff","audio/flac":"flac",
         "audio/ogg":"ogg","audio/mp4":"mov","video/mp4":"mov","video/quicktime":"mov",
         "video/webm":"matroska","video/x-matroska":"matroska"}[mime]
    if video and not mime.startswith("video/"):
        raise ValueError()
    # Fixed demuxers, no filenames, URLs, subtitles or user-defined filters.
    cmd=[imageio_ffmpeg.get_ffmpeg_exe(),"-v","error","-nostdin","-protocol_whitelist","pipe",
         "-threads","1","-filter_threads","1","-max_pixels","4194304","-f",mux]
    if mux=="mov":
        cmd+=["-enable_drefs","0"]
    cmd+=["-i","pipe:0","-sn","-dn","-map_metadata","-1"]
    if video:
        cmd+=["-map","0:v:0","-an","-vf",filters,"-frames:v","48","-pix_fmt","rgb24","-f","rawvideo"]
    else:
        cmd+=["-map","0:a:0","-vn","-af",filters,"-t","10","-ac","1","-ar","16000","-f","s16le"]
    return subprocess.run(cmd+["pipe:1"],input=raw,stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL,check=True,timeout=25).stdout



def timestamped_video(raw,mime):
    """Return actual selected-frame PTS from the same decode as the pixels."""
    import imageio_ffmpeg
    mux={"video/mp4":"mov","video/quicktime":"mov","video/webm":"matroska","video/x-matroska":"matroska"}[mime]
    cmd=[imageio_ffmpeg.get_ffmpeg_exe(),"-hide_banner","-loglevel","info","-nostats","-nostdin",
         "-copyts","-protocol_whitelist","pipe","-threads","1","-filter_threads","1","-max_pixels","4194304","-f",mux]
    if mux=="mov":
        cmd+=["-enable_drefs","0"]
    filters=("trim=duration=6,select='isnan(prev_selected_t)+gte(t-prev_selected_t,1)',"
             "scale=384:384:force_original_aspect_ratio=decrease,"
             "pad=384:384:(ow-iw)/2:(oh-ih)/2,showinfo")
    cmd+=["-i","pipe:0","-map","0:v:0","-an","-sn","-dn","-map_metadata","-1",
          "-vf",filters,"-frames:v","6","-fps_mode","passthrough","-pix_fmt","rgb24","-f","rawvideo","pipe:1"]
    result=subprocess.run(cmd,input=raw,stdout=subprocess.PIPE,stderr=subprocess.PIPE,check=True,timeout=25)
    stride=384*384*3
    if not stride<=len(result.stdout)<=6*stride or len(result.stdout)%stride or len(result.stderr)>262144:
        raise ValueError("Invalid timed video decode")
    log=result.stderr.decode("utf-8",errors="replace")
    bases=re.findall(r"\[Parsed_showinfo_[^\]]+\] config in time_base:\s*(\d+)/(\d+)",log)
    rows=re.findall(r"\[Parsed_showinfo_[^\]]+\]\s+n:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:",log)
    if len(bases)!=1 or len(rows)!=len(result.stdout)//stride:
        raise ValueError("Frame timestamps unavailable")
    numerator,denominator=map(int,bases[0])
    if not 1<=numerator<=1000000000 or not 1<=denominator<=1000000000:
        raise ValueError("Invalid video time base")
    prior=None;first=None
    for i,(index,pts) in enumerate(rows):
        stamp=Fraction(int(pts)*numerator*1000,denominator)
        if int(index)!=i or abs(stamp)>86400000 or (prior is not None and stamp<=prior):
            raise ValueError("Unordered frame timestamps")
        if first is None:
            first=stamp
        if stamp-first>6000:
            raise ValueError("Frame outside bounded interval")
        prior=stamp
        yield int(stamp),result.stdout[i*stride:(i+1)*stride]


def _caption_time(value):
    match=re.fullmatch(r"(?:(\d{2}):)?(\d{2}):(\d{2})[,.](\d{3})",value)
    if match:
        hours=int(match[1] or 0);minutes=int(match[2]);seconds=int(match[3]);millis=int(match[4])
    else:
        match=re.fullmatch(r"(\d{2}):(\d{2})[.](\d{3})",value)
        if not match:
            raise ValueError("Invalid caption timestamp")
        hours=0;minutes=int(match[1]);seconds=int(match[2]);millis=int(match[3])
    if minutes>59 or seconds>59:
        raise ValueError("Invalid caption timestamp")
    return ((hours*60+minutes)*60+seconds)*1000+millis


def subtitle_cues(source):
    mime=source["mime"]
    raw=base64.b64decode(source["data"],validate=True)
    if (mime not in ("text/vtt","application/x-subrip") or not 1<=len(raw)<=65536
            or hashlib.sha256(raw).hexdigest()!=source["sha256"]):
        raise ValueError("Invalid caption source")
    text=raw.decode("utf-8-sig")
    if "\x00" in text or any(not ch.isprintable() and ch not in "\r\n\t" for ch in text):
        raise ValueError("Invalid caption text")
    lines=text.replace("\r\n","\n").replace("\r","\n").split("\n")
    if mime=="text/vtt":
        if not lines or not lines[0].startswith("WEBVTT"):
            raise ValueError("Invalid WebVTT header")
        lines=lines[1:]
    content="\n".join(lines)
    blocks=re.split(r"\n[ \t]*\n",content)
    output=[]
    total=0
    for block in blocks:
        rows=[line.strip() for line in block.split("\n") if line.strip()]
        if not rows or rows[0].startswith(("NOTE","STYLE","REGION")):
            continue
        timing=next((i for i,line in enumerate(rows) if "-->" in line),None)
        if timing is None:
            continue
        match=re.fullmatch(r"\s*((?:\d{2}:)?\d{2}:\d{2}[,.]\d{3}|\d{2}:\d{2}[.]\d{3})\s+-->\s+((?:\d{2}:)?\d{2}:\d{2}[,.]\d{3}|\d{2}:\d{2}[.]\d{3})(?:\s+.*)?",rows[timing])
        if not match:
            raise ValueError("Invalid caption timing")
        start=_caption_time(match[1]);end=_caption_time(match[2])
        if end<start:
            raise ValueError("Invalid caption interval")
        if start>=20000 or end==start:
            continue
        end=min(end,20000)
        phrase=" ".join(rows[timing+1:])
        phrase=re.sub(r"<[^>]{1,128}>"," ",phrase)
        phrase=html.unescape(phrase)
        phrase=" ".join(phrase.split())
        if not phrase:
            continue
        if len(phrase)>240 or not phrase.isprintable():
            raise ValueError("Caption cue exceeds limit")
        line=f"[{start//1000:02d}.{start%1000:03d}-{end//1000:02d}.{end%1000:03d}] {phrase}"
        total+=len(line.encode("utf-8"))
        if len(output)>=64 or total>1536:
            raise ValueError("Caption track exceeds limit")
        output.append((start,end,phrase))
    if not output:
        raise ValueError("No supported caption cues")
    return sorted(output,key=lambda cue:(cue[0],cue[1]))


def parse_subtitles(source):
    return "\n".join(f"[{a//1000:02d}.{a%1000:03d}-{b//1000:02d}.{b%1000:03d}] {text}"
                    for a,b,text in subtitle_cues(source))



def transform(family,operation,source,write_video):
    from PIL import Image, ImageOps
    raw=source_bytes(source)
    mime=source["mime"]
    buf=io.BytesIO()
    if family=="audio-filter":
        filters={"mono-16khz":"anull","normalize":"loudnorm=I=-18:TP=-1.5:LRA=11",
                 "fade-in":"afade=t=in:d=1","denoise":"afftdn=nr=12:nf=-40",
                 "speech-enhance":"highpass=f=100,lowpass=f=6500,afftdn=nr=8:nf=-40,loudnorm=I=-18:TP=-1.5:LRA=11",
                 "trim-silence":"silenceremove=start_periods=1:start_duration=0.2:start_threshold=-45dB",
                 "clip-0-3s":"atrim=start=0:duration=3,asetpts=PTS-STARTPTS","extract-soundtrack":"anull"}
        if (operation=="extract-soundtrack")!=mime.startswith("video/"):
            raise ValueError()
        pcm=decode(raw,mime,False,filters[operation])
        if not 2<=len(pcm)<=320000 or len(pcm)%2:
            raise ValueError()
        with wave.open(buf,"wb") as out:
            out.setnchannels(1)
            out.setsampwidth(2)
            out.setframerate(16000)
            out.writeframes(pcm)
        return buf.getvalue()
    if family=="image-filter":
        frame=still(mime,raw)
        if operation=="square-crop":
            frame=ImageOps.fit(frame,(384,384),method=Image.Resampling.LANCZOS)
        else:
            frame.thumbnail((384,384),Image.Resampling.LANCZOS)
            frame={"resize-png":lambda f:f,"rotate-right":lambda f:f.transpose(Image.Transpose.ROTATE_270),
                   "mirror":ImageOps.mirror,"grayscale":ImageOps.grayscale,"contrast":ImageOps.autocontrast}[operation](frame)
    else:
        start,seconds={"frame-0s":(0,1),"frame-1s":(1,1),"frame-3s":(3,1),
                       "clip-0-3s":(0,3),"clip-3-6s":(3,3),"clip-0-6s":(0,6)}[operation]
        if (family=="video-frame")!=operation.startswith("frame-"):
            raise ValueError()
        filters=(f"trim=start={start}:duration={seconds},setpts=PTS-STARTPTS,fps=8,"
                 "scale=192:192:force_original_aspect_ratio=decrease,pad=192:192:(ow-iw)/2:(oh-ih)/2")
        frames=decode(raw,mime,True,filters)
        stride=192*192*3
        if len(frames)%stride or not stride<=len(frames)<=seconds*8*stride:
            raise ValueError()
        images=[Image.frombytes("RGB",(192,192),frames[i:i+stride]) for i in range(0,len(frames),stride)]
        if family=="video-clip":
            return write_video(images,8)
        frame=images[0]
    frame.save(buf,format="PNG")
    return buf.getvalue()

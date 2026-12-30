"""Fenced private PCM processing. Only bounded audio bytes cross the model socket."""
import asyncio
import json
import os
import re
import signal
from uuid import UUID, uuid4

import httpx
from durable_worker import DurableWorker, WorkerRPC, WorkerStore, WorkerUnavailable, JobFailure
from local_run_worker import connection

SOCKET = "/run/thinkframe/speech/recognizer.sock"
MEDIA_MIME={".wav":"audio/wav",".aiff":"audio/aiff",".mp3":"audio/mpeg",".flac":"audio/flac",
            ".ogg":"audio/ogg",".m4a":"audio/mp4",".mp4":"video/mp4",".mov":"video/quicktime",
            ".webm":"video/webm",".mkv":"video/x-matroska"}


def media_valid(path,data):
    suffix=path.rsplit(".",1)[-1]
    if suffix=="wav":
        return data[:4]==b"RIFF" and data[8:12]==b"WAVE"
    if suffix=="aiff":
        return data[:4]==b"FORM" and data[8:12]==b"AIFF"
    if suffix=="mp3":
        return data[:3]==b"ID3" or (len(data)>2 and data[0]==0xff and data[1]&0xe0==0xe0)
    if suffix=="flac":
        return data[:4]==b"fLaC"
    if suffix=="ogg":
        return data[:4]==b"OggS"
    if suffix in ("m4a","mp4","mov"):
        return data[4:8]==b"ftyp"
    if suffix in ("webm","mkv"):
        return data[:4]==b"\x1aE\xdf\xa3"
    return False


class SpeechRPC(WorkerRPC):
    _names = WorkerRPC._names | {"speech_context","expire_speech"}


async def recognize(data, digest):
    async with asyncio.timeout(90):
        reader, writer = await asyncio.open_unix_connection(SOCKET)
        try:
            writer.write(digest.encode("ascii")+len(data).to_bytes(4,"big"))
            writer.write(data)
            await writer.drain()
            size = int.from_bytes(await reader.readexactly(4),"big")
            if not 1<=size<=4096:
                raise JobFailure("INVALID_TRANSCRIPT")
            text = (await reader.readexactly(size)).decode()
            if not text.strip() or not text.isprintable():
                raise JobFailure("INVALID_TRANSCRIPT")
            return text
        finally:
            writer.close()


def handler(client,rpc,worker,workspace,digest):
    async def run(job):
        if job.workspace_id != workspace or job.resource_id != job.id:
            raise JobFailure("SPEECH_SCOPE_DENIED")
        async def context():
            row = json.loads(await rpc("speech_context",WorkerStore.binding(job,worker)))
            if (row["workspace_id"]!=str(workspace) or row["actor_id"]!=str(job.actor_id)
                    or row["model"]!=digest or not re.fullmatch(
                        str(workspace)+"/"+str(job.actor_id)+r"/[0-9a-f-]{36}\.(wav|aiff|mp3|flac|ogg|m4a|mp4|mov|webm|mkv)",row["path"])):
                raise JobFailure("SPEECH_SCOPE_DENIED")
            return row
        try:
            source = await context()
            data = bytearray()
            url = "/storage/v1/object/authenticated/thinkframe-media/"+source["path"]
            async with client.stream("GET",url,headers={"Accept-Encoding":"identity"}) as response:
                mime=MEDIA_MIME.get("."+source["path"].rsplit(".",1)[-1])
                if (mime is None or response.status_code!=200
                        or response.headers.get("content-type","").split(";")[0]!=mime
                        or response.headers.get("content-encoding","identity")!="identity"):
                    raise JobFailure("SPEECH_SOURCE_UNAVAILABLE")
                async for chunk in response.aiter_raw():
                    if len(data)+len(chunk)>4194304:
                        raise JobFailure("SPEECH_FILE_LIMIT")
                    data.extend(chunk)
            if len(data)<44 or await context()!=source:
                raise JobFailure("SPEECH_SOURCE_CHANGED")
            if not media_valid(source["path"],data):
                raise JobFailure("SPEECH_SOURCE_UNAVAILABLE")
            text = await recognize(data,digest)
            if await context()!=source:
                raise JobFailure("SPEECH_SOURCE_CHANGED")
            return {"text":text}
        except (OSError, httpx.HTTPError, TimeoutError, WorkerUnavailable):
            raise JobFailure("SPEECH_SERVICE_UNAVAILABLE",retryable=True) from None
        except (asyncio.IncompleteReadError,KeyError,TypeError,ValueError):
            raise JobFailure("SPEECH_UNAVAILABLE") from None
    return run


async def expire(rpc, stop):
    while not stop.is_set():
        try:
            await rpc("expire_speech",{})
        except WorkerUnavailable:
            pass
        try:
            await asyncio.wait_for(stop.wait(),60)
        except TimeoutError:
            pass


async def main():
    if os.getenv("THINKFRAME_LOCAL_SPEECH")!="true":
        raise RuntimeError("Speech disabled")
    workspace=UUID(os.environ["THINKFRAME_SPEECH_WORKSPACE"])
    digest=os.environ["THINKFRAME_SPEECH_DIGEST"]
    if not re.fullmatch("[a-f0-9]{64}",digest):
        raise RuntimeError("Invalid model digest")
    origin,key=connection()
    stop=asyncio.Event()
    for sig in (signal.SIGINT,signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(sig,stop.set)
    async with httpx.AsyncClient(base_url=origin,headers={"apikey":key,"Authorization":"Bearer "+key},
                                 trust_env=False,follow_redirects=False,timeout=10) as client:
        rpc=SpeechRPC(client)
        worker=uuid4()
        engine=DurableWorker(WorkerStore(rpc),{"local_speech":handler(client,rpc,worker,workspace,digest)},
                             lease_seconds=30,worker_id=worker)
        async with asyncio.TaskGroup() as group:
            group.create_task(expire(rpc,stop))
            group.create_task(engine.serve(stop))


if __name__=="__main__":
    asyncio.run(main())

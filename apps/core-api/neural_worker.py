"""Database leases and artifact publication. Only a bounded request crosses the offline socket."""
import asyncio
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
import signal
import re
import os
from uuid import uuid4
from neural_receipt_recovery import import_neural_receipt_page, read_release_envelope

import httpx

from durable_worker import (DurableWorker, WorkerStore, WorkerRPC, WorkerUnavailable,
                            JobCommitted, JobFailure, JobOutcomeUnknown)
from local_run_worker import connection
from graph_media_authorization import source_snapshot
from neural_media import CAPTION_FAMILIES, NeuralCommand, media_dispatch_authorization, registry
from streaming_pcm import with_source_authority

SOCKET="/run/thinkframe/neural/generator.sock"


class NeuralRPC(WorkerRPC):
    _names=WorkerRPC._names | {"claim_neural_job","neural_context","neural_publication_receipt",
        "begin_neural_invocation","interrupt_neural_invocation",
        "prepare_neural_bound_release","record_neural_supervisor_release","record_neural_speech_release",
        "record_neural_termination_request","pending_neural_receipt_import","reconcile_neural_before_transfer",
        "read_neural_longform_checkpoint","begin_neural_longform_chunk",
        "publish_neural_longform_chunk","interrupt_neural_longform_chunk",
        "read_neural_video_checkpoint","begin_neural_video_interval",
        "publish_neural_video_interval","interrupt_neural_video_interval",
        "read_neural_streaming_checkpoint","begin_neural_streaming_chunk",
        "publish_neural_streaming_chunk","interrupt_neural_streaming_chunk"}


async def healthy_routes(*, operation_report=False):
    # The disconnected generator must independently acknowledge its pinned
    # device and inventory before the broker advertises any availability.
    routes=registry()
    async with asyncio.timeout(4):
        reader,writer=await asyncio.open_unix_connection(SOCKET)
        try:
            writer.write(bytes(4))
            await writer.drain()
            status=json.loads(await reader.readline())
        finally:
            writer.close()
    import os
    if (not isinstance(status, dict) or status.get("supervised_process_v1") is not True
            or status.get("signed_admission_v1") is not True
            or status.get("authenticated_checkpoint_receipts_v1") is not True
            or status.get("process_release") not in {"active", "idle"}
            or status.get("registry") != os.environ["THINKFRAME_NEURAL_REGISTRY_SHA256"]):
        return ([],[]) if operation_report else []
    speech=status.get("speech")
    if not isinstance(speech, dict) or speech.get("signed_admission_v1") is not True:
        speech = None
    available=[]
    operations=[]
    for route in routes:
        if route.device!=status["device"] or route.digest not in status["mounted"]:
            continue
        if route.family in CAPTION_FAMILIES:
            if (not isinstance(speech,dict) or speech.get("delegated_receipts_v1") is not True or speech.get("caption_offsets") is not True or
                (speech.get("model"),speech.get("revision"),speech.get("digest"),speech.get("device"),speech.get("workspace"))!=
                (route.model,route.revision,route.digest,"cpu",route.workspace)):
                continue
            operations.append({"route":route.model_dump(exclude_none=True),"operation":"pcm_stream_ctc_v2",
                               "ready":status.get("pcm_stream_ctc_v2") is True})
        if route.family=="video-understanding":
            if not isinstance(speech,dict) or speech.get("delegated_receipts_v1") is not True or (
                    speech.get("model"),speech.get("revision"),speech.get("digest"),speech.get("device"),speech.get("workspace")) != (
                    route.speech_model,route.speech_revision,route.speech_digest,route.speech_device,route.workspace):
                continue
            operations.append({"route":route.model_dump(exclude_none=True),
                               "ready":speech.get("caption_offsets") is True and status.get("video_intervals_ctc_v1") is True})
        available.append(route)
    return (available,operations) if operation_report else available


class Store(WorkerStore):
    async def claim(self,worker,lease_seconds,kinds):
        try:
            routes,operations=await healthy_routes(operation_report=True)
            if not routes or kinds!=("neural_media",):
                raise ValueError()
        except (ValueError,OSError,RecursionError,KeyError,TypeError):
            raise WorkerUnavailable("No authorized deployments") from None
        job=await self._job("claim_neural_job",{"p_worker":str(worker),"p_lease_seconds":lease_seconds,
            "p_routes":[r.model_dump(exclude_none=True) for r in routes],"p_operations":operations})
        if job and (job.kind!="neural_media" or job.state!="running" or job.id!=job.resource_id
                or job.fence<1 or job.cancel_requested or job.effect_started or not job.lease_until
                or job.lease_until>job.deadline or job.result is not None or not 1<=job.attempt<=job.max_attempts
                or not any(str(job.workspace_id)==r.workspace for r in routes)):
            raise WorkerUnavailable("Invalid neural claim")
        return job


async def generate(payload, *, seconds=240, maximum_bytes=524288, release_binding=None, termination_requested=None):
    if not 0 < seconds <= 240 or not 44 <= maximum_bytes <= 524288:
        raise JobFailure("MEDIA_RESOURCE_CEILING_CHANGED")
    async with asyncio.timeout(seconds):
        reader,writer=await asyncio.open_unix_connection(SOCKET)
        try:
            if release_binding is not None:
                metadata=json.dumps(release_binding,ensure_ascii=True,allow_nan=False).encode("ascii")
                if not 1<=len(metadata)<=8192:
                    raise JobOutcomeUnknown()
                writer.write(bytes.fromhex("ffffffff")+len(metadata).to_bytes(4,"big")+metadata)
            writer.write(len(payload).to_bytes(4,"big")+payload)
            await writer.drain()
            size=int.from_bytes(await reader.readexactly(4),"big")
            if size==1:
                raise JobFailure("DEVICE_BUSY",retryable=True)
            if not 44<=size<=maximum_bytes:
                raise JobFailure("GENERATION_UNAVAILABLE")
            return await reader.readexactly(size)
        except (asyncio.CancelledError,OSError,asyncio.IncompleteReadError):
            # Closing this exact invocation requests the supervisor stop. It
            # does not establish termination or release of either allocation.
            writer.close()
            if termination_requested is not None:
                try:
                    async with asyncio.timeout(1):
                        await termination_requested()
                except (TimeoutError,WorkerUnavailable):
                    pass
            raise
        finally:
            writer.close()


async def record_supervisor_release(rpc, dispatch_id, *, speech=False):
    envelope = await asyncio.to_thread(read_release_envelope, dispatch_id, speech=speech)
    if envelope is None:
        raise JobOutcomeUnknown()
    try:
        operation = "record_neural_speech_release" if speech else "record_neural_supervisor_release"
        status = json.loads(await rpc(operation, envelope))
        if status not in ("RECORDED", "ALREADY_RECORDED"):
            raise ValueError("Unexpected neural receipt acknowledgement")
    except (ValueError, WorkerUnavailable, RecursionError):
        raise JobOutcomeUnknown() from None


async def recover_neural_receipts(rpc, stop):
    cursor = None

    async def read(operation, body):
        # Bad, revoked, or not-yet-confirmed evidence must not starve a later
        # dispatch on the same page. Candidate discovery failures retry.
        try:
            async with asyncio.timeout(2):
                return json.loads(await rpc(operation, body))
        except (WorkerUnavailable, TimeoutError, ValueError, RecursionError):
            if operation == "pending_neural_receipt_import":
                raise

    while not stop.is_set():
        try:
            cursor = await import_neural_receipt_page(read, cursor)
            if cursor is None:
                await read("reconcile_neural_before_transfer", {"p_limit": 12})
        except (WorkerUnavailable, TimeoutError, ValueError, RecursionError):
            cursor = None
        try:
            await asyncio.wait_for(stop.wait(), timeout=5 if cursor is not None else 15)
        except TimeoutError:
            pass



async def vision_input(client, job, source):
    path=source["path"]
    if not re.fullmatch(str(job.workspace_id)+"/"+str(job.actor_id)+r"/[0-9a-f-]{36}\.(png|jpg|webp|bmp|mp4|webm|mov|mkv|wav|mp3|aiff|flac|ogg|m4a)",path):
        raise JobFailure("MEDIA_SCOPE_CHANGED")
    data=bytearray()
    async with asyncio.timeout(15),client.stream("GET","/storage/v1/object/authenticated/thinkframe-media/"+path,
            headers={"Accept-Encoding":"identity","Cache-Control":"no-cache"}) as response:
        if (response.status_code!=200 or response.headers.get("content-type","").split(";")[0]!=source["mime"]
                or response.headers.get("content-encoding","identity")!="identity"):
            raise JobFailure("MEDIA_SOURCE_UNAVAILABLE")
        async for chunk in response.aiter_raw():
            if len(data)+len(chunk)>4194304:
                raise JobFailure("MEDIA_FILE_LIMIT")
            data.extend(chunk)
    if len(data)!=source["size"]:
        raise JobFailure("MEDIA_SCOPE_CHANGED")
    return {"token":source["token"],"mime":source["mime"],"sha256":sha256(data).hexdigest(),
            "data":base64.b64encode(data).decode("ascii")}


async def caption_input(client,job,source):
    path=source["path"]
    if not re.fullmatch(str(job.workspace_id)+"/"+str(job.actor_id)+r"/[0-9a-f-]{36}\.(srt|vtt)",path):
        raise JobFailure("CAPTION_SCOPE_CHANGED")
    if source["mime"] not in ("text/vtt","application/x-subrip") or source["size"]>65536:
        raise JobFailure("CAPTION_FILE_LIMIT")
    data=bytearray()
    async with asyncio.timeout(10),client.stream("GET","/storage/v1/object/authenticated/thinkframe-media/"+path,
            headers={"Accept-Encoding":"identity","Cache-Control":"no-cache"}) as response:
        if (response.status_code!=200 or response.headers.get("content-type","").split(";")[0]!=source["mime"]
                or response.headers.get("content-encoding","identity")!="identity"):
            raise JobFailure("CAPTION_SOURCE_UNAVAILABLE")
        async for chunk in response.aiter_bytes():
            if len(data)+len(chunk)>65536:
                raise JobFailure("CAPTION_FILE_LIMIT")
            data.extend(chunk)
    if len(data)!=source["size"]:
        raise JobFailure("CAPTION_SCOPE_CHANGED")
    return {"token":source["token"],"mime":source["mime"],"sha256":sha256(data).hexdigest(),
            "data":base64.b64encode(data).decode("ascii")}


def handler(rpc,worker,client,shutdown=None):
    async def run(job):
        binding=Store.binding(job,worker)
        async def current():
            try:
                source=json.loads(await rpc("neural_context",binding))
                if not isinstance(source,dict) or source.pop("actor_id",None)!=str(job.actor_id):
                    raise ValueError("Changed media actor")
                authorization=source.pop("graph_media_authorization",None)
                media=source.pop("source",None)
                captions=source.pop("caption_source",None)
                if media is not None:
                    if not isinstance(media,dict):
                        raise ValueError("Invalid source")
                    media=source_snapshot(media,job.workspace_id,job.actor_id,media.get("token"),
                                          streaming=source.get("prompt")=="captions-stream")
                if captions is not None:
                    if not isinstance(captions,dict):
                        raise ValueError("Invalid captions")
                    captions=source_snapshot(captions,job.workspace_id,job.actor_id,captions.get("token"),caption=True)
                source["source"]=media["token"] if media else None
                source["caption_source"]=captions["token"] if captions else None
                cmd=NeuralCommand(operation="neural_media",action="submit",consent=True,**source)
                if cmd.id!=job.id or cmd.workspace_id!=job.workspace_id or cmd.route not in registry():
                    raise JobFailure("MODEL_SCOPE_CHANGED")
                authorization=media_dispatch_authorization(authorization,cmd,job.actor_id,media,captions)
                return cmd,media,captions,authorization
            except (ValueError,TypeError,KeyError,RecursionError):
                raise JobFailure("MEDIA_AUTHORIZATION_CHANGED") from None
        try:
            cmd,media,captions,authorization=await current()
            expected=(cmd,media,captions,authorization)
            async def require_current():
                if await current()!=expected:
                    raise JobFailure("MEDIA_SCOPE_CHANGED")

            async def require_consumed():
                try:
                    await require_current()
                except (JobFailure,WorkerUnavailable):
                    raise JobOutcomeUnknown() from None

            async def guarded_generate(request, *, seconds, maximum_bytes, release_binding=None):
                deadline=job.deadline
                if authorization is not None:
                    deadline=min(deadline,datetime.fromisoformat(authorization["expires_at"]))
                remaining=min(seconds,(deadline-datetime.now(timezone.utc)).total_seconds())
                if remaining<=0:
                    raise JobOutcomeUnknown()
                async def invoke():
                    budget=min(remaining,(deadline-datetime.now(timezone.utc)).total_seconds())
                    if budget<=0:
                        raise JobOutcomeUnknown()
                    async def requested():
                        if release_binding is not None:
                            await rpc("record_neural_termination_request",{
                                **binding,"p_dispatch":release_binding["dispatch_id"],
                                "p_broker_shutdown":shutdown is not None and shutdown.is_set()})
                    return await generate(request,seconds=budget,maximum_bytes=maximum_bytes,
                                          release_binding=release_binding,termination_requested=requested)
                try:
                    async with asyncio.timeout(remaining):
                        return await with_source_authority(invoke,require_consumed)
                except (TimeoutError,OSError,WorkerUnavailable):
                    raise JobOutcomeUnknown() from None

            async def record_bound_release(dispatch_id):
                await record_supervisor_release(rpc,str(dispatch_id))
                if cmd.route.family in CAPTION_FAMILIES or cmd.route.family=="video-understanding":
                    await record_supervisor_release(rpc,str(dispatch_id),speech=True)

            async def prepare_bound_release(request,dispatch_id,*,checkpoint):
                digest=sha256(request).hexdigest()
                payload=json.loads(request)
                result=json.loads(await rpc("prepare_neural_bound_release",{
                    **binding,"p_dispatch":str(dispatch_id),"p_request_sha":digest,
                    "p_input_sha":(payload.get("vision") or {}).get("sha256"),"p_checkpoint":checkpoint,
                    "p_caption_sha":(payload.get("captions") or {}).get("sha256")}))
                if (not isinstance(result,dict) or result.get("dispatch_id")!=str(dispatch_id)
                        or result.get("request_sha256")!=digest):
                    raise JobOutcomeUnknown()
                return result

            async def checkpoint_generate(request, *, dispatch_id, seconds, maximum_bytes):
                try:
                    proof=await prepare_bound_release(request,dispatch_id,checkpoint=True)
                    output=await guarded_generate(request,seconds=seconds,maximum_bytes=maximum_bytes,
                                                  release_binding=proof)
                    await record_bound_release(dispatch_id)
                    return output
                except (OSError,TimeoutError,ValueError,TypeError,asyncio.IncompleteReadError,
                        WorkerUnavailable,JobFailure,JobOutcomeUnknown):
                    try:
                        await record_bound_release(dispatch_id)
                    except JobOutcomeUnknown:
                        pass
                    raise JobOutcomeUnknown() from None

            payload=cmd.model_dump(include={"prompt","seed","route"},exclude_none=True)
            streaming=authorization is not None and authorization["execution_contract"].get("schema")=="thinkframe.neural-pcm-streaming.v2"
            if streaming:
                # Full-source bytes are streamed to an anonymous private spool;
                # only each bounded normalized range crosses the model socket.
                payload["vision"]={"sha256":authorization["source_sha256"]}
            elif media:
                payload["vision"]=await with_source_authority(lambda: vision_input(client,job,media),require_current)
            if captions:
                payload["captions"]=await with_source_authority(lambda: caption_input(client,job,captions),require_current)
            execution_deadline=job.deadline
            seconds=240
            maximum_bytes=524288
            if authorization is not None:
                if ((payload.get("vision") or {}).get("sha256")!=authorization["source_sha256"]
                        or (payload.get("captions") or {}).get("sha256")!=authorization["caption_sha256"]):
                    raise JobFailure("MEDIA_SOURCE_DIGEST_CHANGED")
                contract=authorization["execution_contract"]
                payload["execution_contract"]=contract
                expires=datetime.fromisoformat(authorization["expires_at"])
                execution_deadline=min(execution_deadline,expires)
                seconds=min(seconds,contract["wall_seconds"])
                maximum_bytes=contract["output_bytes"]
            if (cmd,media,captions,authorization)!=await current():
                raise JobFailure("MEDIA_SCOPE_CHANGED")
            seconds=min(seconds,(execution_deadline-datetime.now(timezone.utc)).total_seconds())
            if streaming:
                from streaming_caption_worker import generate_streaming
                raw=await generate_streaming(job,worker,rpc,checkpoint_generate,current,(cmd,media,captions,authorization),client)
            elif authorization is not None and authorization["execution_contract"].get("schema")=="thinkframe.neural-video-intervals.v1":
                from video_interval_worker import generate_video_intervals
                raw=await generate_video_intervals(job,worker,rpc,checkpoint_generate,current,(cmd,media,captions,authorization),payload)
            elif authorization is not None and authorization["execution_contract"].get("schema")=="thinkframe.neural-longform-execution.v1":
                from longform_worker import generate_longform
                raw=await generate_longform(job,worker,rpc,checkpoint_generate,current,(cmd,media,captions,authorization),payload)
            else:
                request=json.dumps(payload,ensure_ascii=False,allow_nan=False).encode()
                request_sha=sha256(request).hexdigest()
                try:
                    dispatch=json.loads(await rpc("begin_neural_invocation",{
                        **binding,"p_attempt":job.attempt,
                        "p_route":cmd.route.model_dump(exclude_none=True),"p_request_sha":request_sha}))
                except (WorkerUnavailable,ValueError,TypeError):
                    raise JobOutcomeUnknown() from None
                if (not isinstance(dispatch,dict) or dispatch.get("state")!="DISPATCHED"
                        or dispatch.get("job_id")!=str(job.id) or dispatch.get("attempt")!=job.attempt
                        or dispatch.get("fence")!=job.fence
                        or dispatch.get("request_sha256")!=request_sha
                        or not isinstance(dispatch.get("dispatch_id"),str)
                        or not re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",dispatch["dispatch_id"])):
                    # A consumed barrier is never permission to send the same
                    # logical invocation again, even from the same worker.
                    raise JobOutcomeUnknown()
                try:
                    release_binding=await prepare_bound_release(request,dispatch["dispatch_id"],checkpoint=False)
                    if (not isinstance(release_binding,dict) or release_binding.get("dispatch_id")!=dispatch["dispatch_id"]
                            or release_binding.get("request_sha256")!=request_sha):
                        raise JobOutcomeUnknown()
                    raw=await guarded_generate(request,seconds=seconds,maximum_bytes=maximum_bytes,
                                               release_binding=release_binding)
                    await record_bound_release(dispatch["dispatch_id"])
                except (OSError,TimeoutError,ValueError,TypeError,asyncio.IncompleteReadError,WorkerUnavailable,JobFailure,JobOutcomeUnknown):
                    try:
                        await record_bound_release(dispatch["dispatch_id"])
                    except JobOutcomeUnknown:
                        pass
                    try:
                        await rpc("interrupt_neural_invocation",{
                            **binding,"p_attempt":job.attempt,"p_dispatch":dispatch["dispatch_id"]})
                    except WorkerUnavailable:
                        pass
                    raise JobOutcomeUnknown() from None
            await require_consumed()
        except (OSError,httpx.HTTPError,TimeoutError,asyncio.IncompleteReadError,WorkerUnavailable):
            raise JobFailure("GENERATOR_INTERRUPTED",retryable=True) from None
        try:
            publication={**binding,"p_route":cmd.route.model_dump(exclude_none=True),
                "p_input":payload["vision"]["sha256"] if media else None,
                "p_caption_input":payload["captions"]["sha256"] if captions else None,
                "p_bytes":base64.b64encode(raw).decode(),"p_sha":sha256(raw).hexdigest(),
                "p_execution_contract":None,"p_attempt":job.attempt,"p_dispatch":None,
                "p_process_reaped":None,"p_workspace":str(job.workspace_id),"p_actor":str(job.actor_id)}
            if authorization is not None:
                publication["p_execution_contract"]=authorization["execution_contract"]
            if not streaming and not (authorization is not None and authorization["execution_contract"].get("schema") in {
                    "thinkframe.neural-video-intervals.v1","thinkframe.neural-longform-execution.v1"}):
                publication.update({"p_attempt":job.attempt,"p_dispatch":dispatch["dispatch_id"],
                                    "p_process_reaped":True})
        except (ValueError, TypeError, RecursionError):
            raise JobOutcomeUnknown() from None
        try:
            status=json.loads(await rpc("neural_publication_receipt",publication))
            if status not in ("SUCCEEDED","CANCELLED","FAILED"):
                raise WorkerUnavailable("Media publication unconfirmed")
        except (WorkerUnavailable, ValueError, TypeError, RecursionError):
            # The no-bytes branch can only read the committed proof. Never
            # repeat generation, assembly, publication or process settlement.
            proof={key:value for key,value in publication.items() if key!="p_bytes"}
            try:
                confirmed=json.loads(await rpc("neural_publication_receipt",proof))
            except (WorkerUnavailable, ValueError, TypeError, RecursionError):
                raise JobOutcomeUnknown() from None
            if confirmed!="SUCCEEDED":
                raise JobOutcomeUnknown()
        # Publication owns the database's terminal transition and receipt.
        raise JobCommitted()
    return run


async def main():
    if os.getenv("THINKFRAME_NEURAL_ENABLED")!="true":
        raise RuntimeError("Neural worker disabled")
    origin,key=connection()
    worker=uuid4()
    stop=asyncio.Event()
    loop=asyncio.get_running_loop()
    for number in (signal.SIGINT,signal.SIGTERM):
        loop.add_signal_handler(number,stop.set)
    async with httpx.AsyncClient(base_url=origin,headers={"apikey":key,"Authorization":"Bearer "+key},
                                  trust_env=False,follow_redirects=False,timeout=10) as client:
        rpc=NeuralRPC(client)
        recovery = asyncio.create_task(recover_neural_receipts(rpc, stop))
        try:
            await DurableWorker(Store(rpc),{"neural_media":handler(rpc,worker,client,shutdown=stop)},
                                lease_seconds=15,worker_id=worker).serve(stop)
        finally:
            recovery.cancel()
            await asyncio.gather(recovery, return_exceptions=True)


if __name__ == "__main__":
    asyncio.run(main())

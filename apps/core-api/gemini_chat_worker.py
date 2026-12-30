"""Dedicated fenced Gemini chat worker; no automatic retry or paid fallback."""
import asyncio
import json
import logging
import os
import re
import signal
from uuid import uuid4, UUID
from time import monotonic

import httpx
from fastapi import HTTPException
from durable_worker import WorkerUnavailable, SourceRevoked, DurableWorker, JobCommitted, JobFailure, JobOutcomeUnknown, WorkerRPC, WorkerStore
from gemini_chat_contracts import Context, caller_allowed, enabled, read_profile, profile_for
from gemini_live_worker import _configuration, dispatch
from execution_json import decode_execution_json
from gemini_runtime import _live_scope
from gemini_objective import GRAPH_CALL, root_request
from graph_model_contracts import GeminiGraphAuthorization, read_graph_model_contract
from provider_contracts import CredentialReference, ExecutionRequest, Message, ModelCapabilities, ModelReference
from provider_routing import RouteCandidate, RouteTarget
from provider_runtime import RuntimeErrorCode, prepare_gemini_payload

class GeminiChatRPC(WorkerRPC):
    _names=WorkerRPC._names | {"worker_provider_readiness","hosted_listener_poll","route_still_current","read_gemini_chat_context","hold_timed_gemini","purge_expired_gemini_chats","record_gemini_token_count_evidence","read_graph_model_authorization","adopt_graph_model_quota_reservation"}

class HostedStore(WorkerStore):
    next_poll=0.0

    async def provider_readiness(self):
        user=UUID(os.environ["AI_GEMINI_LIVE_USER_ID"])
        workspace=UUID(os.environ["AI_GEMINI_LIVE_WORKSPACE_ID"])
        model=os.environ["AI_GEMINI_MODEL_ID"]
        profile=profile_for(model)
        if (not caller_allowed(user,workspace) or os.getenv("PYTHON_VAULT_RUNTIME_ENABLED")!="true"
                or os.getenv("PYTHON_GEMINI_LIVE_EXECUTION_ENABLED")!="true"):
            return {"runtime_configured":0}
        observed=json.loads(await self._rpc("worker_provider_readiness",{"p_workspace":str(workspace),"p_actor":str(user),
            "p_account":str(UUID(os.environ["AI_GEMINI_LIVE_ACCOUNT_ID"])),
            "p_credential":str(UUID(os.environ["AI_GEMINI_LIVE_CREDENTIAL_ID"])),
            "p_model":model,"p_profile":profile.evidence_sha256,"p_bound":profile.input_tokens_upper_bound}))
        if not isinstance(observed,dict):
            raise WorkerUnavailable("Invalid readiness observation")
        return {**observed,"runtime_configured":1}

    async def claim(self,worker,lease_seconds,kinds):
        if monotonic()>=self.next_poll:
            self.next_poll=monotonic()+10
            try:
                user=UUID(os.environ["AI_GEMINI_LIVE_USER_ID"])
                workspace=UUID(os.environ["AI_GEMINI_LIVE_WORKSPACE_ID"])
                model=os.environ["AI_GEMINI_MODEL_ID"]
                profile=profile_for(model)
                if (caller_allowed(user,workspace) and os.getenv("PYTHON_VAULT_RUNTIME_ENABLED")=="true"
                        and os.getenv("PYTHON_GEMINI_LIVE_EXECUTION_ENABLED")=="true"):
                    await self._rpc("hosted_listener_poll",{"p_workspace":str(workspace),"p_actor":str(user),
                        "p_account":str(UUID(os.environ["AI_GEMINI_LIVE_ACCOUNT_ID"])),
                        "p_credential":str(UUID(os.environ["AI_GEMINI_LIVE_CREDENTIAL_ID"])),
                        "p_model":model,"p_profile":profile.evidence_sha256,"p_bound":profile.input_tokens_upper_bound})
            except (WorkerUnavailable,KeyError,ValueError,OSError,RecursionError):
                # A missing heartbeat expires the advisory candidate. Ordinary
                # queued jobs retain their independent dispatch and quota checks.
                pass
        return await super().claim(worker,lease_seconds,kinds)


def make_handler(rpc,store,worker_id):
    async def handle(job):
        if not caller_allowed(job.actor_id,job.workspace_id) or job.resource_id!=job.id:
            raise JobFailure("LIVE_EXECUTION_DISABLED")
        binding=store.binding(job,worker_id)

        async def read_graph_authorization():
            value=read_graph_model_contract(await rpc("read_graph_model_authorization",binding))
            if value is not None:
                if not isinstance(value,GeminiGraphAuthorization):
                    raise ValueError("Graph operation type changed")
                value.require_scope(job.id,job.workspace_id,job.actor_id)
            return value

        try:
            context=Context.model_validate_json(await rpc("read_gemini_chat_context",binding))
            if (context.id,context.workspace_id,context.actor_id)!=(job.id,job.workspace_id,job.actor_id):
                raise ValueError("Context mismatch")
            profile=read_profile(context)
            if json.loads(await rpc("route_still_current",{**binding,"p_evidence":profile.evidence_sha256})) is not True:
                raise ValueError("Route revoked")
            graph_authorization=await read_graph_authorization()
        except Exception:
            raise JobFailure("GEMINI_EVIDENCE_UNAVAILABLE") from None
        credential=CredentialReference(account_id=context.account.account_id,
            credential_id=context.account.credential_id,provider_id="gemini")
        model=ModelReference(provider_id="gemini",model_id=context.model_id)
        request=ExecutionRequest(request_id=job.id,workspace_id=job.workspace_id,user_id=job.actor_id,
            model=model,credential=credential,messages=(Message(role="user",content=context.prompt),),
            max_output_tokens=context.max_output,timeout_seconds=30)
        token_ceiling=profile.input_tokens_upper_bound+context.max_output
        payload=prepare_gemini_payload(context.model_id,request.messages,context.max_output)
        if graph_authorization is not None:
            try:
                graph_authorization.require_request(request,token_ceiling)
                manifest=decode_execution_json(context.prompt)
                if (not isinstance(manifest,dict) or manifest.get("intake")!=GRAPH_CALL
                        or (context.prompt,context.max_output)!=root_request(
                            job.id,manifest["task"],manifest["maximum"],adaptive=GRAPH_CALL,
                            aggregate_input_limit=manifest.get("aggregate_input_limit"),
                            aggregate_total_limit=manifest.get("aggregate_total_limit"))):
                    raise ValueError("Exact graph manifest changed")
            except (ValueError,TypeError,KeyError,RecursionError,RuntimeErrorCode,HTTPException):
                raise JobFailure("GEMINI_GRAPH_REQUEST_CHANGED") from None
        candidate=RouteCandidate(target=RouteTarget(model=model,credential=credential),
            request_id=job.id,workspace_id=job.workspace_id,user_id=job.actor_id,
            account=context.account,evidence=context.evidence,
            capabilities=ModelCapabilities(text_input=True,text_output=True,streaming=True,
                output_token_limit=context.catalog_output_limit),
            input_tokens_upper_bound=profile.input_tokens_upper_bound,context_window=profile.context_window,
            remaining_requests=context.remaining_requests,health="healthy",
            observed_at=context.health.observed_at,priority=0)
        if not _live_scope(request,candidate):
            raise JobFailure("LIVE_EXECUTION_DISABLED")
        committed=False
        mark_attempted=False
        marked=False
        hold_attempted=False

        async def before_token_count(url,payload_digest,ceiling):
            if not caller_allowed(job.actor_id,job.workspace_id):
                raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
            if json.loads(await rpc("route_still_current",{**binding,"p_evidence":profile.evidence_sha256})) is not True:
                raise RuntimeErrorCode("CONTEXT_REVOKED")
            if (url!=payload.url or payload_digest!=payload.payload_digest or ceiling!=token_ceiling):
                raise RuntimeErrorCode("PROVIDER_REQUEST_CHANGED")
            try:
                current=await read_graph_authorization()
                if current!=graph_authorization:
                    raise ValueError("Graph authorization changed")
                if current is not None:
                    current.require_request(request,ceiling)
            except (ValueError,TypeError,KeyError,RecursionError,WorkerUnavailable):
                raise RuntimeErrorCode("GRAPH_AUTHORIZATION_UNAVAILABLE") from None

        async def before_dispatch():
            nonlocal mark_attempted, marked
            await before_token_count(payload.url,payload.payload_digest,token_ceiling)
            mark_attempted=True
            try:
                marked=await store.mark_effect(job,worker_id)
            except SourceRevoked:
                # The barrier returned an explicit, non-ambiguous refusal.
                # Let the runtime release its unused reservation.
                mark_attempted=False
                raise RuntimeErrorCode("CONTEXT_REVOKED") from None
            if not marked:
                raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")

        async def adopt_reservation(ceiling):
            if graph_authorization is None:
                raise RuntimeErrorCode("GRAPH_QUOTA_ADMISSION_UNAVAILABLE")
            await before_token_count(payload.url,payload.payload_digest,ceiling)
            try:
                receipt=json.loads(await rpc("adopt_graph_model_quota_reservation",{
                    **binding,"p_token_ceiling":ceiling}))
            except Exception:
                raise RuntimeErrorCode("GRAPH_QUOTA_ADMISSION_UNAVAILABLE") from None
            expected={"state":"admitted_unclaimed","request_id":str(job.id),
                "workspace_id":str(job.workspace_id),"actor_id":str(job.actor_id),
                "grant_digest":graph_authorization.grant_digest,"worker_id":str(worker_id),
                "fence":job.fence,"token_ceiling":ceiling}
            if receipt!=expected:
                raise RuntimeErrorCode("GRAPH_QUOTA_ADMISSION_UNAVAILABLE")
            return True

        async def record_token_count(evidence):
            if (not isinstance(evidence,dict) or evidence.get("request_digest")!=payload.payload_digest
                    or evidence.get("model_id")!=context.model_id):
                raise RuntimeErrorCode("TOKEN_EVIDENCE_BINDING_MISMATCH")
            try:
                status=json.loads(await rpc("record_gemini_token_count_evidence",{
                    **binding,"p_evidence":evidence}))
            except Exception:
                raise RuntimeErrorCode("TOKEN_EVIDENCE_OUTCOME_UNKNOWN") from None
            if (not isinstance(status,dict) or status.get("state") not in ("recorded","already_recorded")
                    or status.get("status")!=evidence.get("status")
                    or not isinstance(status.get("evidence_digest"),str)
                    or not re.fullmatch(r"[a-f0-9]{64}",status["evidence_digest"])):
                raise RuntimeErrorCode("TOKEN_EVIDENCE_OUTCOME_UNKNOWN")

        async def hold(answer,reason,usage,first_ms,stream_ms):
            nonlocal committed, hold_attempted
            hold_attempted=True
            status=json.loads(await rpc("hold_timed_gemini",{**binding,
                "p_first":first_ms,"p_stream":stream_ms,
                "p_answer":answer,"p_finish":reason,"p_input":usage.input_tokens,
                "p_output":usage.output_tokens,"p_total":usage.total_tokens}))
            if status!="SUCCEEDED":
                raise RuntimeErrorCode("ACCOUNTING_PENDING")
            committed=True
        try:
            result=await dispatch(request,candidate,{context.health.scope:context.health},
                before_dispatch=before_dispatch,before_token_count=before_token_count,
                adopt_reservation=adopt_reservation if graph_authorization is not None else None,
                record_token_count=record_token_count,
                hold_answer=hold)
        except RuntimeErrorCode as error:
            if committed:
                raise JobCommitted() from None
            code=error.code
        else:
            if committed:
                raise JobCommitted()
            code=result.code
        if (mark_attempted and not marked) or (hold_attempted and not committed):
            raise JobOutcomeUnknown()
        raise JobFailure(code if isinstance(code,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{0,63}",code)
                         else "GEMINI_EXECUTION_UNAVAILABLE")
    return handle

async def main():
    if not enabled() or os.getenv("PYTHON_GEMINI_LIVE_EXECUTION_ENABLED")!="true":
        raise RuntimeError("Gemini durable execution disabled")
    origin,key=_configuration()
    stop=asyncio.Event()
    loop=asyncio.get_running_loop()
    for sig in (signal.SIGTERM,signal.SIGINT):
        try:
            loop.add_signal_handler(sig,stop.set)
        except NotImplementedError:
            signal.signal(sig,lambda *_:loop.call_soon_threadsafe(stop.set))
    async with httpx.AsyncClient(base_url=origin,headers={"apikey":key,"Authorization":"Bearer "+key},
                                trust_env=False,follow_redirects=False,timeout=10,verify=True) as client:
        rpc=GeminiChatRPC(client)
        store=HostedStore(rpc)
        worker_id=uuid4()
        worker=DurableWorker(store,{"gemini_chat":make_handler(rpc,store,worker_id)},
            lease_seconds=45,worker_id=worker_id)
        logging.getLogger("thinkframe.worker").info("Gemini durable worker started")
        await worker.serve(stop)

if __name__=="__main__":
    asyncio.run(main())

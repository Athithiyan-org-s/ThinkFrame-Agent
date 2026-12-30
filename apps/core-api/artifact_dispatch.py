"""Caller-scoped export approvals and the isolated, single-destination consumer."""
import asyncio
import hashlib
import hmac
import ipaddress
import json
import logging
import os
import re
import time
import sys
from pathlib import Path
from datetime import datetime, timezone
from typing import Literal
from urllib.parse import unquote, urlsplit
from uuid import UUID

import asyncpg
import httpx
from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field, model_validator

from worker_secret import worker_secret


ExternalAction = Literal["create_work_item_v1", "publish_review_notice_v1"]
ACTION_PATHS = {
    "create_work_item_v1": "/thinkframe/work-items",
    "publish_review_notice_v1": "/thinkframe/review-notices",
}


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Delivery(Record):
    operation: Literal["delivery"]
    kind: Literal["artifact"]
    workspace_id: UUID
    action: Literal["list", "request", "review", "approve", "reject", "queue", "revoke"]
    id: UUID | None = None
    artifact: UUID | None = None
    revision: int | None = Field(default=None, ge=1, le=100)
    content: dict[str, str] | None = Field(default=None, repr=False, max_length=2)
    digest: str | None = Field(default=None, pattern="^[0-9a-f]{64}$")
    host: str | None = Field(default=None, max_length=253)
    consent: ExplicitConsent | None = None
    objective_id: UUID | None = None
    agent_id: str | None = Field(default=None, pattern=r"^[a-z][a-z0-9_-]{0,23}$")
    binding_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    external_action: ExternalAction | None = None

    @model_validator(mode="after")
    def scope(self):
        if ((self.objective_id is None) != (self.agent_id is None)
                or self.objective_id is not None and self.action != "request"
                or self.binding_digest is not None and self.action not in ("approve","reject","queue","revoke")
                or self.external_action is not None and (
                    self.action not in ("request","approve","reject","queue","revoke")
                    or self.action == "request" and self.objective_id is None
                    or self.action != "request" and self.binding_digest is None)):
            raise ValueError("Invalid action binding")
        return self


class Entry(Record):
    workspace_id: UUID
    id: UUID
    author: UUID
    reviewer: UUID | None
    artifact: UUID
    revision: int
    saved_at: datetime
    digest: str = Field(pattern="^[0-9a-f]{64}$")
    host: str
    state: Literal["pending","approved","rejected","revoked","queued","sending","accepted","unknown","expired"]
    created_at: datetime
    expires_at: datetime
    decided_at: datetime | None
    queued_at: datetime | None
    sent_at: datetime | None
    closed_at: datetime | None
    objective_id: UUID | None = None
    agent_id: str | None = Field(default=None, pattern=r"^[a-z][a-z0-9_-]{0,23}$")
    binding_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    external_action: ExternalAction | None = None
    receipt_id: UUID | None = None
    receipt_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    receipt_outcome: Literal["applied","not_applied"] | None = None
    receipt_observed_at: datetime | None = None

    @model_validator(mode="after")
    def scope(self):
        if ((self.objective_id is None) != (self.agent_id is None)
                or (self.objective_id is None) != (self.binding_digest is None)
                or len({self.receipt_id is None,self.receipt_digest is None,
                        self.receipt_outcome is None,self.receipt_observed_at is None}) != 1
                or self.receipt_id is not None and self.state not in ("accepted","unknown")
                or self.external_action is not None and self.objective_id is None
                or self.reviewer == self.author):
            raise ValueError("Invalid authorization evidence")
        return self


class Inbox(Record):
    actor_id: UUID
    workspace_id: UUID
    admin: bool
    destination: str | None
    enabled_actions: list[ExternalAction] | None = Field(default=None, max_length=2)
    body: str | None = Field(repr=False, max_length=32000)
    entries: list[Entry] = Field(max_length=50)

    def matches(self, cmd: Delivery, actor: UUID):
        if self.actor_id != actor or self.workspace_id != cmd.workspace_id:
            return False
        if cmd.action != "list" and (len(self.entries) != 1 or self.entries[0].id != cmd.id):
            return False
        if any(e.workspace_id != self.workspace_id or (e.author != actor and not self.admin)
               for e in self.entries):
            return False
        if cmd.action == "request":
            entry = self.entries[0]
            if (entry.author != actor or entry.artifact != cmd.artifact or entry.revision != cmd.revision
                    or entry.host != cmd.host or entry.objective_id != cmd.objective_id
                    or entry.agent_id != cmd.agent_id or entry.external_action != cmd.external_action):
                return False
        elif cmd.action in ("approve","reject","queue","revoke"):
            entry = self.entries[0]
            if (entry.digest != cmd.digest or entry.host != cmd.host or entry.binding_digest != cmd.binding_digest
                    or entry.external_action != cmd.external_action):
                return False
        return self.body is None or (
            cmd.action == "review" and hashlib.sha256(self.body.encode()).hexdigest() == self.entries[0].digest
        )


def enabled():
    return (os.getenv("THINKFRAME_APPROVALS_ENABLED") == "true"
            and os.getenv("THINKFRAME_ARTIFACT_DELIVERY") == "true")


def connection():
    url = urlsplit(worker_secret("THINKFRAME_DELIVERY_DSN"))
    user = unquote(url.username or "")
    if (url.scheme not in {"postgres", "postgresql"} or not url.password
            or not re.fullmatch(r"thinkframe_delivery_login(?:_[a-z0-9_]+)?(?:\.[a-z0-9]+)?", user)
            or not re.fullmatch("[a-zA-Z0-9.-]+", url.hostname or "")
            or not re.fullmatch("/[a-zA-Z0-9_-]+", url.path) or url.query or url.fragment):
        raise ValueError("Invalid delivery database configuration")
    return asyncpg.connect(host=url.hostname, user=user, password=unquote(url.password), port=url.port or 5432,
                           database=url.path[1:], ssl="verify-full", timeout=3, command_timeout=4,
                           statement_cache_size=0)


async def consume(workspace, host, address, key, effect=None, receipt_key=None):
    db = await connection()
    try:
        # This autocommitted claim is never replayed, including on process exit.
        if effect is not None and (effect not in ACTION_PATHS or receipt_key is None):
            raise ValueError("External action not configured")
        raw = (await db.fetchval("select private.take_external_action($1,$2,$3)", workspace, host, effect)
               if effect is not None else await db.fetchval("select private.take_artifact($1,$2)", workspace, host))
        if not raw:
            return False
        job = json.loads(raw)
        identifier = UUID(job["id"])
        claim = UUID(job["claim"])
        data = job["body"].encode()
        if (job.get("external_action") != effect or job["host"] != host or job["workspace"] != str(workspace) or len(data) > 32000
                or hashlib.sha256(data).hexdigest() != job["digest"]):
            raise ValueError("Mismatched artifact")
        timestamp = str(int(time.time()))
        signed = (timestamp + "." + str(identifier) + ".").encode() + data
        headers = {
            "Host": host, "Content-Type":"application/json", "Accept-Encoding":"identity", "Idempotency-Key":str(identifier),
            "X-ThinkFrame-Time":timestamp, "X-ThinkFrame-Signature":hmac.digest(key, signed, "sha256").hex(),
        }
        binding = job.get("binding_digest")
        if binding is not None:
            if not isinstance(binding,str) or not re.fullmatch(r"[a-f0-9]{64}",binding):
                raise ValueError("Invalid action binding")
            # V2 signs the authority as well as the payload. Legacy manual
            # deliveries retain their original receiver signature format.
            signed = (timestamp+"."+str(identifier)+"."+str(workspace)+"."+binding+".").encode()+data
            headers.update({"X-ThinkFrame-Action-Binding":binding,"X-ThinkFrame-Workspace":str(workspace),
                            "X-ThinkFrame-Signature-Version":"2",
                            "X-ThinkFrame-Signature":hmac.digest(key,signed,"sha256").hex()})
        route = "/thinkframe/artifacts"
        if effect is not None:
            if binding is None:
                raise ValueError("Missing action binding")
            route = ACTION_PATHS[effect]
            signed = (timestamp+"."+str(identifier)+"."+str(workspace)+"."+binding+"."+effect+".").encode()+data
            headers.update({"X-ThinkFrame-Action":effect,"X-ThinkFrame-Signature-Version":"3",
                            "X-ThinkFrame-Signature":hmac.digest(key,signed,"sha256").hex()})
        accepted = False
        receipt = None
        receipt_digest = None
        try:
            # Pin the destination address, verify the hostname with TLS and never follow redirects.
            async with asyncio.timeout(8), httpx.AsyncClient(trust_env=False, follow_redirects=False) as http:
                async with http.stream("POST", f"https://{address}{route}", headers=headers,
                                       extensions={"sni_hostname":host}, content=data) as response:
                    if effect is None:
                        accepted = 200 <= response.status_code < 300
                    elif 200 <= response.status_code < 300:
                        if response.headers.get("Content-Encoding", "identity") != "identity":
                            raise ValueError("Unsupported receipt encoding")
                        raw = bytearray()
                        async for chunk in response.aiter_raw(chunk_size=4096):
                            raw.extend(chunk)
                            if len(raw)>8192:
                                raise ValueError("Receipt too large")
                        candidate, candidate_digest = verify_receipt(bytes(raw), workspace, host, receipt_key)
                        if (candidate.delivery_id != identifier or candidate.binding_digest != binding
                                or candidate.payload_digest != job["digest"]):
                            raise ValueError("Receipt binding mismatch")
                        receipt, receipt_digest = candidate, candidate_digest
                        accepted = receipt.outcome == "applied"
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError):
            pass
        if receipt is not None:
            # The HTTP operation is outside the recovery boundary. Reuse only
            # this already verified statement and the original one-shot claim.
            observed = datetime.fromtimestamp(receipt.observed_at_ms/1000,tz=timezone.utc)
            args = (workspace, host, identifier, claim, receipt.payload_digest, binding,
                    receipt.receipt_id, receipt.outcome, observed, receipt_digest)
            sql = "select private.settle_external_receipt($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)"
            try:
                recorded = await db.fetchval(sql, *args)
            except (TimeoutError, OSError, asyncpg.PostgresConnectionError, asyncpg.InterfaceError):
                recovery = await connection()
                try:
                    recorded = await recovery.fetchval(sql, *args)
                finally:
                    await recovery.close(timeout=1)
            if recorded is not True:
                raise RuntimeError("Receipt not recorded")
        else:
            await db.execute("select private.finish_artifact($1,$2,$3)", identifier, claim, accepted)
        return True
    finally:
        await db.close(timeout=1)


class ReceiverReceipt(Record):
    version: Literal[1]
    workspace_id: UUID
    host: str = Field(pattern=r"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$",max_length=253)
    delivery_id: UUID
    payload_digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    binding_digest: str | None
    receipt_id: UUID
    outcome: Literal["applied","not_applied"]
    observed_at_ms: int = Field(strict=True,gt=0,le=253402300799999)


def independent_receipt_key():
    """The receiver's authentication key must not be the outgoing signing key."""
    if not os.getenv("THINKFRAME_RECEIPT_KEY_FILE") or os.getenv("THINKFRAME_RECEIPT_KEY"):
        raise ValueError("Receiver receipt key must be mounted separately")
    receipt_key = worker_secret("THINKFRAME_RECEIPT_KEY").encode("ascii")
    delivery_key = worker_secret("THINKFRAME_DELIVERY_KEY").encode("ascii")
    if len(receipt_key)<32 or hmac.compare_digest(receipt_key,delivery_key):
        raise ValueError("Independent receiver key required")
    return receipt_key


def read_receipt(path: str, workspace: UUID, host: str):
    """Verify bounded offline evidence; never contact the receiver."""
    with Path(path).open("rb") as stream:
        raw = stream.read(8193)
    return verify_receipt(raw, workspace, host, independent_receipt_key())


def verify_receipt(raw: bytes, workspace: UUID, host: str, receipt_key: bytes):
    if len(raw)>8192:
        raise ValueError("Receipt too large")
    def unique(pairs):
        result={}
        for name,value in pairs:
            if name in result:
                raise ValueError("Duplicate receipt field")
            result[name]=value
        return result
    envelope=json.loads(raw,object_pairs_hook=unique)
    if not isinstance(envelope,dict) or set(envelope)!={"receipt","signature"}:
        raise ValueError("Invalid receipt envelope")
    receipt=ReceiverReceipt.model_validate(envelope["receipt"])
    canonical=json.dumps(receipt.model_dump(mode="json"),sort_keys=True,separators=(",",":"),ensure_ascii=True).encode("ascii")
    signature=envelope["signature"]
    if (receipt.workspace_id!=workspace or receipt.host!=host or not isinstance(signature,str)
            or not re.fullmatch(r"[a-f0-9]{64}",signature)
            or not hmac.compare_digest(signature,hmac.digest(receipt_key,b"thinkframe-receipt-v1\n"+canonical,"sha256").hex())):
        raise ValueError("Receiver receipt signature or scope mismatch")
    return receipt,hashlib.sha256(canonical).hexdigest()


async def reconcile_file(path: str):
    if not enabled():
        raise RuntimeError("Delivery disabled")
    workspace=UUID(os.environ["THINKFRAME_DELIVERY_WORKSPACE"])
    host=os.environ["THINKFRAME_DELIVERY_HOST"]
    receipt,digest=read_receipt(path,workspace,host)
    observed=datetime.fromtimestamp(receipt.observed_at_ms/1000,tz=timezone.utc)
    db=await connection()
    try:
        recorded=await db.fetchval("select private.record_artifact_receipt($1,$2,$3,$4,$5,$6,$7,$8,$9)",
            workspace,host,receipt.delivery_id,receipt.payload_digest,receipt.binding_digest,
            receipt.receipt_id,receipt.outcome,observed,digest)
        if recorded is not True:
            raise RuntimeError("Receipt not recorded")
    finally:
        await db.close(timeout=1)


async def main():
    if not enabled():
        raise RuntimeError("Delivery disabled")
    workspace = UUID(os.environ["THINKFRAME_DELIVERY_WORKSPACE"])
    host = os.environ["THINKFRAME_DELIVERY_HOST"]
    address = ipaddress.IPv4Address(os.environ["THINKFRAME_DELIVERY_IP"])
    key = worker_secret("THINKFRAME_DELIVERY_KEY").encode("ascii")
    if (not address.is_global or address.is_multicast or len(key) < 32 or len(host) > 253
            or not re.fullmatch(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", host)):
        raise RuntimeError("Invalid destination or signing key")
    configured = os.getenv("THINKFRAME_DELIVERY_ACTION", "deliver_artifact_v1")
    if configured != "deliver_artifact_v1" and configured not in ACTION_PATHS:
        raise RuntimeError("Unknown external action")
    effect = None if configured == "deliver_artifact_v1" else configured
    receipt_key = independent_receipt_key() if effect else None
    while True:
        try:
            async with asyncio.timeout(18):
                handled = await consume(workspace, host, address, key, effect, receipt_key)
            await asyncio.sleep(2 if handled else 15)
        except Exception:
            logging.warning("Artifact delivery unavailable")
            await asyncio.sleep(30)


if __name__ == "__main__":
    if len(sys.argv)==3 and sys.argv[1]=="--reconcile-receipt":
        asyncio.run(reconcile_file(sys.argv[2]))
    elif len(sys.argv)==1:
        asyncio.run(main())
    else:
        raise SystemExit("Use artifact_dispatch or --reconcile-receipt <file>")

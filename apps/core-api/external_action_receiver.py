"""Optional, separately operated reference receiver for two fixed effects.

This is NOT part of the public ThinkFrame app, and is never started by the core.
It accepts one configured workspace, hostname and action behind operator TLS.
Its SQLite file contains receiver-owned records and independent signed receipts.
"""
import asyncio
import hashlib
import hmac
import json
import os
import re
import sqlite3
import sys
import time
from pathlib import Path
from uuid import UUID, uuid4

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse

from worker_secret import worker_secret

PATHS = {"create_work_item_v1": "/thinkframe/work-items",
         "publish_review_notice_v1": "/thinkframe/review-notices"}
HEX = re.compile(r"^[a-f0-9]{64}$")
HOST = re.compile(r"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$")
MAX_BODY = 32000


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")


def unique(pairs):
    result = {}
    for name, value in pairs:
        if name in result:
            raise ValueError("Duplicate field")
        result[name] = value
    return result


def uuid_text(value):
    result = str(UUID(value))
    if result != value:
        raise ValueError("Noncanonical identity")
    return result


def config():
    workspace = uuid_text(os.environ["THINKFRAME_RECEIVER_WORKSPACE"])
    host = os.environ["THINKFRAME_RECEIVER_HOST"]
    action = os.environ["THINKFRAME_RECEIVER_ACTION"]
    path = Path(os.environ["THINKFRAME_RECEIVER_DB"])
    for name in ("THINKFRAME_RECEIVER_REQUEST_KEY", "THINKFRAME_RECEIVER_RECEIPT_KEY"):
        if not os.getenv(name+"_FILE") or os.getenv(name):
            raise ValueError("Receiver keys require distinct mounted files")
    request_key = worker_secret("THINKFRAME_RECEIVER_REQUEST_KEY").encode("ascii")
    receipt_key = worker_secret("THINKFRAME_RECEIVER_RECEIPT_KEY").encode("ascii")
    if (not HOST.fullmatch(host) or len(host)>253 or action not in PATHS
            or not path.is_absolute() or path.is_symlink()
            or len(request_key)<32 or len(receipt_key)<32 or hmac.compare_digest(request_key, receipt_key)):
        raise ValueError("Invalid receiver configuration")
    return workspace, host, action, path, request_key, receipt_key


def database(path):
    # The file must be on a local, operator-controlled volume; do not use
    # network filesystems or a shared database with the ThinkFrame sender.
    db = sqlite3.connect(path, timeout=3, isolation_level=None)
    db.execute("PRAGMA foreign_keys=ON")
    db.execute("PRAGMA synchronous=FULL")
    return db


def initialize(path):
    os.umask(0o077)
    db = database(path)
    try:
        db.executescript("""
        create table if not exists receipts(
          delivery_id text primary key,
          workspace text not null,
          host text not null,
          action text not null,
          payload_digest text not null,
          binding_digest text not null,
          envelope text not null
        );
        create table if not exists work_items(
          delivery_id text primary key references receipts(delivery_id),
          workspace text not null,
          studio text not null,
          description text not null,
          state text not null default 'open' check(state in ('open','closed'))
        );
        create table if not exists review_notices(
          delivery_id text primary key references receipts(delivery_id),
          workspace text not null,
          studio text not null,
          message text not null,
          state text not null default 'unread' check(state in ('unread','read'))
        );
        """)
    finally:
        db.close()


def apply(path, workspace, host, action, delivery_id, binding, digest, payload, receipt_key):
    db = database(path)
    try:
        db.execute("BEGIN IMMEDIATE")
        prior = db.execute(
            "select workspace,host,action,payload_digest,binding_digest,envelope from receipts where delivery_id=?",
            (delivery_id,)).fetchone()
        if prior is not None:
            if prior[:5] != (workspace, host, action, digest, binding):
                raise ValueError("Conflicting effect identity")
            db.execute("COMMIT")
            return json.loads(prior[5])
        receipt = {
            "version": 1, "workspace_id": workspace, "host": host,
            "delivery_id": delivery_id, "payload_digest": digest, "binding_digest": binding,
            "receipt_id": str(uuid4()), "outcome": "applied",
            "observed_at_ms": time.time_ns()//1_000_000,
        }
        envelope = {"receipt": receipt,
                    "signature": hmac.digest(receipt_key, b"thinkframe-receipt-v1\n"+canonical(receipt),"sha256").hex()}
        db.execute("insert into receipts values(?,?,?,?,?,?,?)",
                   (delivery_id, workspace, host, action, digest, binding, canonical(envelope).decode("ascii")))
        if action == "create_work_item_v1":
            db.execute("insert into work_items(delivery_id,workspace,studio,description) values(?,?,?,?)",
                       (delivery_id, workspace, payload["studio"], payload["text"]))
        elif action == "publish_review_notice_v1":
            db.execute("insert into review_notices(delivery_id,workspace,studio,message) values(?,?,?,?)",
                       (delivery_id, workspace, payload["studio"], payload["text"]))
        else:
            raise ValueError("Unsupported action")
        db.execute("COMMIT")
        return envelope
    except BaseException:
        if db.in_transaction:
            db.execute("ROLLBACK")
        raise
    finally:
        db.close()


def create_app():
    workspace, host, action, path, request_key, receipt_key = config()
    initialize(path)
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

    @app.post(PATHS[action])
    async def receive(request: Request):
        def header(name):
            values = request.headers.getlist(name)
            if len(values)!=1:
                raise ValueError("Invalid header")
            return values[0]
        try:
            timestamp = header("x-thinkframe-time")
            identifier = uuid_text(header("idempotency-key"))
            binding = header("x-thinkframe-action-binding")
            signature = header("x-thinkframe-signature")
            if (header("host") != host or header("x-thinkframe-workspace") != workspace
                    or header("x-thinkframe-action") != action
                    or header("x-thinkframe-signature-version") != "3"
                    or header("content-type").split(";")[0].strip() != "application/json"
                    or request.headers.get("content-encoding","identity") != "identity"
                    or not re.fullmatch(r"[0-9]{1,12}",timestamp)
                    or abs(time.time()-int(timestamp))>60
                    or not HEX.fullmatch(binding) or not HEX.fullmatch(signature)):
                raise ValueError("Invalid request scope")
            data = bytearray()
            async with asyncio.timeout(5):
                async for chunk in request.stream():
                    data.extend(chunk)
                    if len(data)>MAX_BODY:
                        raise HTTPException(413,"Payload too large")
            signed = (timestamp+"."+identifier+"."+workspace+"."+binding+"."+action+".").encode()+data
            if not hmac.compare_digest(signature,hmac.digest(request_key,signed,"sha256").hex()):
                raise ValueError("Invalid signature")
            payload = json.loads(data,object_pairs_hook=unique)
            if (not isinstance(payload,dict) or set(payload)!={"studio","text"}
                    or payload["studio"] not in ("research","coding","data","documents","creative")
                    or not isinstance(payload["text"],str) or not payload["text"].strip()
                    or len(payload["text"].encode())>12000):
                raise ValueError("Invalid effect payload")
            digest=hashlib.sha256(data).hexdigest()
            envelope=await asyncio.to_thread(apply,path,workspace,host,action,identifier,binding,digest,payload,receipt_key)
            return JSONResponse(envelope,headers={"Cache-Control":"no-store"})
        except HTTPException:
            raise
        except (ValueError, TypeError, KeyError, TimeoutError, UnicodeError, RecursionError):
            raise HTTPException(400,"Effect rejected") from None
        except sqlite3.Error:
            raise HTTPException(503,"Effect outcome unavailable") from None

    return app


def export_receipt(identifier):
    workspace, host, action, path, _, _ = config()
    if not path.is_file():
        raise ValueError("Receiver database unavailable")
    db = database(path)
    try:
        row=db.execute("select envelope from receipts where delivery_id=? and workspace=? and host=? and action=?",
                       (uuid_text(identifier),workspace,host,action)).fetchone()
        if row is None:
            raise ValueError("Receipt unavailable")
        print(row[0])
    finally:
        db.close()


if __name__=="__main__":
    if len(sys.argv)==3 and sys.argv[1]=="--receipt":
        export_receipt(sys.argv[2])
    else:
        raise SystemExit("Run uvicorn external_action_receiver:create_app --factory or use --receipt <delivery UUID>")

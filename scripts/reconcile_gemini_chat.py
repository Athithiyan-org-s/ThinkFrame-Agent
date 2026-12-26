"""Privileged operator-only Gemini reconciliation. No model invocation."""
import argparse
import asyncio
import hashlib
import json
import os
import stat
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID


@contextmanager
def input_file(path):
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    with os.fdopen(fd, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ValueError("Regular file required")
        yield stream


def reconciliation_dsn():
    value = os.getenv("AI_GEMINI_RECONCILIATION_DSN")
    filename = os.getenv("AI_GEMINI_RECONCILIATION_DSN_FILE")
    if bool(value) == bool(filename):
        raise ValueError("Select one independent reconciliation identity")
    if filename:
        if not Path(filename).is_absolute():
            raise ValueError("Absolute mount required")
        with input_file(filename) as stream:
            value = stream.read(8195).decode("ascii").rstrip("\r\n")
    if not value or len(value)>8192 or not value.isprintable():
        raise ValueError("Invalid reconciliation identity")
    return value


def unique_fields(items):
    record = {}
    for key, value in items:
        if key in record:
            raise ValueError("Ambiguous receipt")
        record[key] = value
    return record


async def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipt",required=True,type=Path)
    parser.add_argument("--independent-evidence",required=True,type=Path)
    parser.add_argument("--confirm-independent-zero-cost",required=True,action="store_true")
    args=parser.parse_args()
    if args.receipt.samefile(args.independent_evidence):
        raise ValueError("Separate evidence required")
    with input_file(args.receipt) as handle:
        raw=handle.read(8193)
    if len(raw)>8192:
        raise ValueError("Receipt too large")
    receipt=json.loads(raw, object_pairs_hook=unique_fields)
    keys={"request_id","receipt_id","project_number","verified_at","input_tokens","output_tokens","total_tokens"}
    if not isinstance(receipt,dict) or set(receipt)!=keys:
        raise ValueError("Invalid receipt")
    request_id=UUID(receipt["request_id"])
    receipt_id=UUID(receipt["receipt_id"])
    project=receipt["project_number"]
    stamp=datetime.fromisoformat(receipt["verified_at"])
    if (not isinstance(project,str) or not project.isascii() or not project.isdigit()
            or not 6<=len(project)<=20 or stamp.utcoffset() is None
            or stamp>datetime.now(timezone.utc)):
        raise ValueError("Invalid receipt binding")
    i,o,t=(receipt[name] for name in ("input_tokens","output_tokens","total_tokens"))
    if any(type(n)is not int for n in (i,o,t)) or not (0<=i<=1000000 and 1<=o<=512 and i+o<=t<=1000000):
        raise ValueError("Invalid usage")
    digest=hashlib.sha256()
    size=0
    with input_file(args.independent_evidence) as handle:
        while chunk:=handle.read(65536):
            size+=len(chunk)
            if size>16*1024*1024:
                raise ValueError("Evidence too large")
            digest.update(chunk)
    if not size:
        raise ValueError("Evidence is empty")
    import asyncpg
    # This DSN must belong to a separately provisioned reconciliation login.
    # The SQL function independently checks membership in its NOLOGIN role.
    conn=await asyncpg.connect(reconciliation_dsn(),ssl="verify-full",statement_cache_size=0,
        timeout=10,command_timeout=15)
    try:
        # Do not pass any receipt fields to a runtime, credential writer or
        # privileged administration login, even where roles overlap.
        independent=await conn.fetchval("""
            select not (rolsuper or rolbypassrls or rolcreaterole)
              and pg_has_role(session_user,'thinkframe_gemini_reconciler','member')
              and not pg_has_role(session_user,'thinkframe_runtime_reader','member')
              and not pg_has_role(session_user,'thinkframe_byok_writer','member')
              and not pg_has_role(session_user,'service_role','member')
              from pg_catalog.pg_roles where rolname=session_user
        """)
        if independent is not True:
            raise ValueError("Independent reconciliation login required")
        result=await conn.fetchval("select private.reconcile_gemini_chat($1::uuid,$2::uuid,$3::text,$4::text,$5::timestamptz,$6::bigint,$7::bigint,$8::bigint)",
            request_id,receipt_id,project,digest.hexdigest(),stamp,i,o,t)
        if result not in {"SETTLED","ALREADY_SETTLED"}:
            raise RuntimeError("Receipt not confirmed")
        print(result)
    finally:
        await conn.close()

if __name__=="__main__":
    try:
        asyncio.run(main())
    except Exception:
        raise SystemExit("Reconciliation not confirmed. Review authoritative status before repeating.") from None

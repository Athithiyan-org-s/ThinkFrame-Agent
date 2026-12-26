"""Invoke one bounded existing knowledge-retention operation on local maintenance.

This is an explicit operator timer client, not an application user endpoint.
It never receives a database key, source identifier or private content.
"""
import http.client
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys
from urllib.parse import urlsplit


def token():
    path = Path(os.environ["THINKFRAME_KNOWLEDGE_RETENTION_SECRET_FILE"])
    if not path.is_absolute():
        raise ValueError()
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as source:
        record = os.fstat(source.fileno())
        if not stat.S_ISREG(record.st_mode) or record.st_mode & 0o007:
            raise ValueError()
        raw = source.read(1020)
    value = raw.decode("ascii").rstrip("\r\n")
    if not re.fullmatch(r"[!-~]{32,1017}", value):
        raise ValueError()
    return value


def run():
    origin = urlsplit(os.getenv("THINKFRAME_MAINTENANCE_ORIGIN", "http://127.0.0.1:8020"))
    if (origin.scheme != "http" or origin.hostname != "127.0.0.1" or origin.port is None
            or not 1024 <= origin.port <= 65535 or any((origin.username, origin.password, origin.path, origin.query, origin.fragment))):
        raise ValueError()
    credential = token()
    client = http.client.HTTPConnection("127.0.0.1", origin.port, timeout=50)
    try:
        client.request("POST", "/internal/knowledge/retention", body=b"", headers={
            "Authorization": "Bearer " + credential, "Content-Length": "0", "Accept": "application/json",
        })
        response = client.getresponse()
        raw = response.read(8193)
        if response.status != 200 or len(raw) > 8192:
            raise ValueError()
        value = json.loads(raw)
        if not isinstance(value, dict) or set(value) != {"data", "requestId"}:
            raise ValueError()
        data = value["data"]
        if not isinstance(data, dict) or set(data) != {
                "documents_removed", "memories_removed", "chunks_removed", "more_pending", "historical_copies_retained"}:
            raise ValueError()
        if (any(type(data[key]) is not int or not 0 <= data[key] <= maximum for key, maximum in
                (("documents_removed", 100), ("memories_removed", 100), ("chunks_removed", 51200)))
                or data["documents_removed"] + data["memories_removed"] > 100
                or data["chunks_removed"] > data["documents_removed"] * 512
                or type(data["more_pending"]) is not bool or data["historical_copies_retained"] is not True):
            raise ValueError()
        # Only bounded aggregate counts are emitted. No credential, request
        # identifier, source content or tenant identifier is written to logs.
        print(json.dumps(data, sort_keys=True, separators=(",", ":")))
    finally:
        client.close()


if __name__ == "__main__":
    def deadline(_signum, _frame):
        raise TimeoutError()

    signal.signal(signal.SIGALRM, deadline)
    signal.alarm(55)
    try:
        run()
    except (OSError, ValueError, KeyError, TypeError, UnicodeError, http.client.HTTPException):
        print("Knowledge retention outcome unconfirmed; inspect private maintenance availability.", file=sys.stderr)
        sys.exit(1)
    finally:
        signal.alarm(0)

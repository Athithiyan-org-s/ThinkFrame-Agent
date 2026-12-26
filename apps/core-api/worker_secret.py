"""Load a worker-only secret from a bounded mounted file or legacy env."""
import os
from pathlib import Path


def worker_secret(name: str) -> str:
    direct = os.getenv(name, "")
    filename = os.getenv(name + "_FILE", "")
    if not filename:
        return direct
    if direct:
        raise ValueError("Ambiguous worker secret source")
    path = Path(filename)
    if not path.is_absolute() or not path.is_file():
        raise ValueError("Worker secret file unavailable")
    try:
        with path.open("rb") as stream:
            value = stream.read(8195)
        if len(value) > 8194:
            raise ValueError
        key = value.decode("ascii").rstrip("\r\n")
        if not 1 <= len(key) <= 8192:
            raise ValueError
        return key
    except (OSError, UnicodeError, ValueError):
        raise ValueError("Worker secret file unavailable") from None

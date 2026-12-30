"""Decode execution decisions and evidence without silently replacing fields."""
import json
import math


class InvalidExecutionJSON(ValueError):
    """An ambiguous or malformed message cannot confirm an operation."""


def _unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise InvalidExecutionJSON("Duplicate field")
    return fields


def _finite(token):
    number = float(token)
    if not math.isfinite(number):
        raise InvalidExecutionJSON("Non-finite number")
    return number


def decode_execution_json(body: bytes | bytearray | str):
    try:
        text = body if isinstance(body, str) else body.decode("utf-8")
        value = json.loads(text, object_pairs_hook=_unique_fields, parse_constant=_finite, parse_float=_finite)
        # Python accepts isolated UTF-16 escapes. Do not pass them to a
        # UTF-8 sink that might replace them or fail after dispatch.
        if "\\u" in text or isinstance(body, str) and not text.isascii():
            json.dumps(value, ensure_ascii=False).encode("utf-8")
        return value
    except (ValueError, RecursionError):
        # Keep private payloads out of diagnostics, including JSONDecodeError.doc.
        raise InvalidExecutionJSON("Invalid execution message") from None


def checked_command(body: bytes | bytearray) -> bytes:
    """Keep JSON-mode validation (including strict UUIDs) after checking field uniqueness."""
    decode_execution_json(body)
    return bytes(body)

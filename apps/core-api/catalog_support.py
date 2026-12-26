"""Shared defensive JSON boundary for discovery adapters."""

import json
from decimal import Decimal
from typing import Annotated

from pydantic import Field

TokenCount = Annotated[int, Field(strict=True, gt=0, le=2**53 - 1)]


def _unique_object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate JSON key")
        result[key] = value
    return result


def _reject_constant(_: str) -> None:
    raise ValueError("Non-finite JSON constant")


def decode_catalog_json(body: bytes | bytearray, *, exact_floats: bool = False) -> object:
    return json.loads(body.decode("utf-8"), object_pairs_hook=_unique_object, parse_constant=_reject_constant, parse_float=Decimal if exact_floats else float)

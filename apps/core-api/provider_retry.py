"""Offline provider failure advice; never authorizes or dispatches requests."""

import math
import re
from dataclasses import dataclass
from datetime import datetime
from email.utils import parsedate_to_datetime
from typing import Literal


@dataclass(frozen=True, slots=True)
class FailureAdvice:
    code: str
    replan_after_seconds: float | None = None
    requires_reconciliation: bool = False
    credential_review: bool = False
    executable: Literal[False] = False


def _retry_after(value: str, now: datetime) -> float | None:
    if not isinstance(value, str) or len(value) > 128 or not value.isascii():
        return None
    if any(ord(char) < 32 or ord(char) == 127 for char in value):
        return None
    value = value.strip()
    if re.fullmatch(r"[0-9]+", value):
        return float(int(value))
    try:
        # Accept the canonical HTTP-date form, not arbitrary email dates.
        if not re.fullmatch(r"[A-Z][a-z]{2}, [0-9]{2} [A-Z][a-z]{2} [0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2} GMT", value):
            return None
        date = parsedate_to_datetime(value)
        if date is None or date.utcoffset() is None:
            return None
        return max(0.0, (date - now).total_seconds())
    except (ValueError, TypeError, OverflowError):
        return None


def advise_failure(
    *,
    failure: Literal["http", "network", "timeout", "cancelled"],
    dispatch: Literal["not_sent", "confirmed_rejected", "unknown"],
    now: datetime,
    status: int | None = None,
    retry_after: str | None = None,
    retries_used: int = 0,
    remaining_seconds: float = 30.0,
    jitter: float = 0.0,
    emitted_output: bool = False,
) -> FailureAdvice:
    """Advise only; any new attempt needs fresh free-policy and quota checks.

    Dispatch is trusted transport evidence. A status alone cannot establish
    confirmed rejection before execution. Unknown outcomes must reconcile.
    """
    if (
        failure not in ("http", "network", "timeout", "cancelled")
        or dispatch not in ("not_sent", "confirmed_rejected", "unknown")
        or (failure == "http" and (type(status) is not int or not 300 <= status <= 599))
        or (failure != "http" and status is not None)
        or type(retries_used) is not int or not 0 <= retries_used <= 2
        or type(remaining_seconds) not in (int, float) or not math.isfinite(remaining_seconds)
        or not 0 <= remaining_seconds <= 30
        or type(jitter) not in (int, float) or not math.isfinite(jitter) or not 0 <= jitter <= 1
        or type(emitted_output) is not bool
        or not isinstance(now, datetime) or now.utcoffset() is None
        or (failure == "http" and dispatch == "not_sent")
        or (failure != "http" and dispatch == "confirmed_rejected")
    ):
        raise ValueError("Invalid failure advice context")

    transient = False
    credential_review = False
    if failure == "cancelled":
        code = "PROVIDER_STREAM_CANCELLED"
    elif failure == "timeout" or status == 408:
        code, transient = "PROVIDER_STREAM_TIMEOUT", True
    elif failure == "network":
        code, transient = "PROVIDER_UNAVAILABLE", True
    elif status in (401, 403):
        code, credential_review = "PROVIDER_AUTH_FAILED", True
    elif status == 402:
        code = "PROVIDER_COST_UNSAFE"
    elif status == 429:
        code, transient = "PROVIDER_RATE_LIMITED", True
    elif status in (500, 502, 503, 504):
        code, transient = "PROVIDER_UNAVAILABLE", True
    elif status is not None and 400 <= status < 500:
        code = "INVALID_REQUEST"
    else:
        code = "PROVIDER_UNAVAILABLE"

    reconcile = dispatch == "unknown" or emitted_output
    delay = None
    if transient and not reconcile and retries_used < 2:
        minimum = 0.0 if retry_after is None else _retry_after(retry_after, now)
        if minimum is not None:
            # Exponential backoff with positive jitter; never shorten a server delay.
            candidate = max(minimum, 0.5 * (2 ** retries_used) * (1 + jitter))
            if candidate < remaining_seconds:
                delay = candidate
    return FailureAdvice(code, delay, reconcile, credential_review)

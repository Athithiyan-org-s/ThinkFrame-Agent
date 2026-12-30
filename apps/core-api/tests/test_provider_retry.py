from datetime import UTC, datetime, timedelta
from email.utils import format_datetime

import pytest

from provider_retry import advise_failure

NOW = datetime(2026, 12, 6, 7, 0, tzinfo=UTC)


def http(status=429, **kwargs):
    return advise_failure(**({"failure": "http", "dispatch": "confirmed_rejected", "now": NOW, "status": status} | kwargs))


@pytest.mark.parametrize("status,code", [(401, "PROVIDER_AUTH_FAILED"), (403, "PROVIDER_AUTH_FAILED"), (402, "PROVIDER_COST_UNSAFE"), (400, "INVALID_REQUEST"), (404, "INVALID_REQUEST"), (302, "PROVIDER_UNAVAILABLE"), (501, "PROVIDER_UNAVAILABLE")])
def test_terminal_failures(status, code):
    result = http(status)
    assert result.code == code
    assert result.replan_after_seconds is None
    assert result.credential_review == (status in (401, 403))
    assert result.executable is False


@pytest.mark.parametrize("status", [408, 429, 500, 502, 503, 504])
def test_transient_rejected_requires_new_plan(status):
    result = http(status)
    assert result.replan_after_seconds == 0.5
    assert result.executable is False
    assert not result.requires_reconciliation


@pytest.mark.parametrize("status", [401, 402, 408, 429, 500, 503])
def test_unknown_dispatch_requires_reconciliation(status):
    result = http(status, dispatch="unknown")
    assert result.requires_reconciliation and result.replan_after_seconds is None
    assert not result.executable


def test_partial_output_forbids_replay():
    result = http(emitted_output=True)
    assert result.requires_reconciliation and result.replan_after_seconds is None


@pytest.mark.parametrize("header", ["5", format_datetime(NOW + timedelta(seconds=5), usegmt=True)])
def test_respects_retry_after(header):
    assert http(retry_after=header).replan_after_seconds == 5


@pytest.mark.parametrize("header", ["30", "120", "9" * 128, "-1", "1.2", "", "not-a-date", "1\n2", "１２", "9" * 129])
def test_unusable_header_never_causes_early_retry(header):
    assert http(retry_after=header).replan_after_seconds is None


def test_backoff_budget_and_deadline():
    assert http(retries_used=1, jitter=0.5).replan_after_seconds == 1.5
    assert http(retries_used=2).replan_after_seconds is None
    assert http(remaining_seconds=0.5).replan_after_seconds is None
    assert http(retry_after=format_datetime(NOW - timedelta(seconds=1), usegmt=True)).replan_after_seconds == 0.5


@pytest.mark.parametrize("failure", ["network", "timeout", "cancelled"])
def test_transport_failures(failure):
    result = advise_failure(failure=failure, dispatch="not_sent", now=NOW)
    assert (result.replan_after_seconds is not None) == (failure != "cancelled")
    unknown = advise_failure(failure=failure, dispatch="unknown", now=NOW)
    assert unknown.requires_reconciliation and unknown.replan_after_seconds is None
    assert not result.executable and not unknown.executable


@pytest.mark.parametrize("kwargs", [{"status": True}, {"status": 200}, {"dispatch": "not_sent"}, {"retries_used": True}, {"retries_used": 3}, {"remaining_seconds": float("nan")}, {"jitter": -1}, {"now": NOW.replace(tzinfo=None)}, {"emitted_output": 1}])
def test_invalid_context_fails_closed(kwargs):
    with pytest.raises(ValueError, match="Invalid failure advice context"):
        http(**kwargs)

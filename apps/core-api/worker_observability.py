"""Opt-in loopback exporter; never stores job identifiers, payloads or credentials."""
import asyncio
import hmac
import os
import re
from collections import Counter
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from time import monotonic

PORTS = {"knowledge_ingest": 8061, "local_chat": 8062, "workflow_run": 8063, "gemini_chat": 8064, "local_speech": 8065, "neural_media": 8066, "hardware": 8067, "model_training": 8068}
OUTCOMES = frozenset({"LOST", "SUCCEEDED", "FAILED", "QUEUED", "CANCELLED",
    "RECONCILIATION_REQUIRED", "COMMITTED", "OUTCOME_UNKNOWN", "lease_lost", "interrupted"})


QUEUE_KEYS=frozenset({"ready","delayed","oldest_seconds","leased","expired","reconciliation","cancelling"})
DEVICE_KEYS=frozenset({"cpu_leases","gpu_leases","gpu_devices_in_use","gpu_routes","cpu_routes"})
NEURAL_REPLACEMENT_KEYS = frozenset({"neural_replacement_candidates"} | {
    "neural_replacement_" + name for name in (
        "primary_hold", "delegated_hold", "missing_release_receipt", "uncertain_execution",
        "insufficient_budget", "device_unavailable", "entitlement_restricted",
        "authorization_unavailable", "stale_graph_revision", "source_not_retained",
        "awaiting_review", "evaluation_unavailable",
    )
})
NEURAL_KEYS=NEURAL_REPLACEMENT_KEYS | frozenset({"neural_active_attempts","neural_primary_holds","neural_cpu_holds","neural_gpu_holds",
    "neural_speech_holds","neural_pending_receipts","neural_missing_receipts","neural_uncertain_dispatch",
    "neural_interrupted_attempts","neural_unresolved_release","neural_pending_settlement",
    "neural_reconciliation_required","neural_oldest_hold_seconds","neural_blocked_replacement"})
CONTRACT_KEYS = frozenset({
    "objective_contract_rejected", "objective_groups_offered", "objective_groups_selected",
    "objective_citation_selected", "objective_listener_stale", "objective_conditional_review",
})
REVIEW_KEYS = frozenset({
    "objective_ambiguous_sources",
    "objective_interpreted",
    "objective_specialist_unavailable",
    "objective_index_observed",
    "objective_index_unknown",
    "objective_connector_unknown",
    "objective_storage_rejected",
    "objective_resource_review",
    "objective_compaction_offered",
    "objective_source_rejected",
    "objective_incompatible",
})
ROUTE_PLANNING_KEYS = frozenset({
    "objective_hosted_eligible",
    "objective_hosted_unavailable",
    "objective_hosted_restricted",
    "objective_hosted_admitted",
    "objective_hosted_uncertain",
    "objective_graph_proposed",
    "objective_graph_admitted",
    "objective_graph_revised",
    "objective_graph_blocked",
    "objective_budget_rejected",
    "objective_admission_history_missing",
})
OBJECTIVE_KEYS = frozenset({
    "objectives_received", "objective_clarifications", "objective_clarification_pending",
    "objective_single_agent_plans", "objective_multi_agent_plans", "objective_plan_details_unavailable",
    "objective_capability_unavailable", "objective_context_rejected", "objective_resource_blocked",
    "objective_review_blocked", "objective_planning_active", "objective_planning_interrupted",
    "objective_planning_failures", "objective_invalid_plans", "objective_authorization_blocked",
    "objective_planning_recoveries", "objective_planning_completed", "objective_planning_duration_ms",
})
EXTRA_KEYS={"local_chat":DEVICE_KEYS|{"specialist_waiting","specialist_running"},"neural_media":DEVICE_KEYS|NEURAL_KEYS,"model_training":DEVICE_KEYS,
            "gemini_chat":{"provider_claims","provider_ambiguous"}}

READINESS_FLAGS=frozenset({"runtime_configured","binding_current","credential_evidence_current",
    "account_evidence_current","billing_evidence_current","model_evidence_current","catalog_evidence_current",
    "health_evidence_current","worker_binding_current","minimum_request_headroom"})
READINESS_SCOPES=("provider","model","user","workspace")
READINESS_COUNTS=frozenset({"input_upper_bound","quota_windows_current","account_requests_remaining"}|
    {scope+"_"+unit+"_remaining" for scope in READINESS_SCOPES for unit in ("requests","tokens")})


class WorkerMetrics:
    def __init__(self, kinds):
        self.kinds = tuple(sorted(kinds))
        self.polls = Counter()
        self.attempts = Counter()
        self.elapsed = Counter()
        self.active = 0
        self.started = monotonic()
        self.last_poll = None
        self.gauges=None
        self.sampled=None
        self.readiness=None
        self.readiness_sampled=None
        self.graph=None
        self.graph_sampled=None

    async def observe(self,load):
        kind=self.kinds[0]
        expected=QUEUE_KEYS|EXTRA_KEYS.get(kind,set())
        supported = (expected, expected | OBJECTIVE_KEYS, expected | OBJECTIVE_KEYS | ROUTE_PLANNING_KEYS,
                     expected | OBJECTIVE_KEYS | ROUTE_PLANNING_KEYS | REVIEW_KEYS,
                     expected | OBJECTIVE_KEYS | ROUTE_PLANNING_KEYS | REVIEW_KEYS | CONTRACT_KEYS) if kind == "local_chat" else (expected,)
        while True:
            try:
                async with asyncio.timeout(3):
                    values=await load(kind)
                if not isinstance(values,dict) or set(values) not in supported or any(
                        type(v) is not int or not 0<=v<=2**53-1 for v in values.values()):
                    raise ValueError("Invalid pressure observation")
                self.gauges=values
                self.sampled=monotonic()
            except Exception:
                # A failed read cannot block the worker or report a false zero.
                self.gauges=None
            await asyncio.sleep(15)

    async def observe_readiness(self,load):
        while True:
            try:
                async with asyncio.timeout(3):
                    values=await load()
                if (not isinstance(values,dict) or "runtime_configured" not in values
                    or set(values)-(READINESS_FLAGS|READINESS_COUNTS)
                    or any(type(v) is not int or not 0<=v<=2**53-1 for v in values.values())
                    or any(values[k] not in (0,1) for k in READINESS_FLAGS if k in values)
                    or values.get("quota_windows_current",0)>4
                    or any((scope+"_requests_remaining" in values)!=(scope+"_tokens_remaining" in values)
                        for scope in READINESS_SCOPES)):
                    raise ValueError("Invalid readiness observation")
                self.readiness=values
                self.readiness_sampled=monotonic()
            except Exception:
                self.readiness=None
            await asyncio.sleep(15)

    async def observe_graph(self,load):
        from graph_observability import GRAPH_KEYS
        while True:
            try:
                async with asyncio.timeout(3):
                    values=await load()
                if (not isinstance(values,dict) or set(values)!=GRAPH_KEYS
                        or any(type(v) is not int or not 0<=v<=2**53-1 for v in values.values())):
                    raise ValueError("Invalid graph observation")
                self.graph=values
                self.graph_sampled=monotonic()
            except Exception:
                # Graph sampling cannot block dispatch or erase a queue sample.
                self.graph=None
            await asyncio.sleep(15)

    def poll(self, status):
        if status in {"idle", "claimed", "unavailable"}:
            self.polls[status] += 1
            self.last_poll = monotonic()

    def finish(self, kind, outcome, elapsed):
        if kind not in self.kinds:
            return
        outcome = outcome if outcome in OUTCOMES else "interrupted"
        key = (kind, outcome)
        self.attempts[key] += 1
        self.elapsed[key] += max(0, min(86400, elapsed))

    def render(self):
        now = monotonic()
        lines = [
            "# TYPE thinkframe_worker_uptime_seconds gauge",
            f"thinkframe_worker_uptime_seconds {now-self.started:.3f}",
            "# TYPE thinkframe_worker_active gauge",
            f"thinkframe_worker_active {self.active}",
            "# TYPE thinkframe_worker_last_poll_age_seconds gauge",
            f"thinkframe_worker_last_poll_age_seconds {now-self.last_poll if self.last_poll is not None else -1:.3f}",
            "# TYPE thinkframe_worker_polls_total counter",
        ]
        for status in ("idle", "claimed", "unavailable"):
            lines.append(f'thinkframe_worker_polls_total{{outcome="{status}"}} {self.polls[status]}')
        lines += ["# TYPE thinkframe_worker_attempts_total counter", "# TYPE thinkframe_worker_attempt_seconds_total counter"]
        for kind in self.kinds:
            for outcome in sorted(OUTCOMES):
                key = (kind, outcome)
                labels = f'kind="{kind}",outcome="{outcome}"'
                lines += [f"thinkframe_worker_attempts_total{{{labels}}} {self.attempts[key]}",
                          f"thinkframe_worker_attempt_seconds_total{{{labels}}} {self.elapsed[key]:.6f}"]
        if self.kinds and self.kinds[0] in PORTS:
            current=self.gauges is not None and self.sampled is not None and now-self.sampled<=45
            lines.extend(["# TYPE thinkframe_worker_ledger_available gauge",
                          f"thinkframe_worker_ledger_available {int(current)}"])
            if current:
                for key,value in sorted(self.gauges.items()):
                    lines.extend([f"# TYPE thinkframe_worker_ledger_{key} gauge",
                                  f"thinkframe_worker_ledger_{key} {value}"])
        if self.kinds==("gemini_chat",):
            current=self.readiness is not None and self.readiness_sampled is not None and now-self.readiness_sampled<=45
            lines.extend(["# TYPE thinkframe_worker_readiness_available gauge",
                          f"thinkframe_worker_readiness_available {int(current)}"])
            if current:
                for key,value in sorted(self.readiness.items()):
                    lines.extend([f"# TYPE thinkframe_worker_readiness_{key} gauge",
                                  f"thinkframe_worker_readiness_{key} {value}"])
        if self.kinds==("workflow_run",):
            current=self.graph is not None and self.graph_sampled is not None and now-self.graph_sampled<=45
            lines.extend(["# TYPE thinkframe_worker_graph_available gauge",
                          f"thinkframe_worker_graph_available {int(current)}"])
            if current:
                for key,value in sorted(self.graph.items()):
                    lines.extend([f"# TYPE thinkframe_worker_graph_{key} gauge",
                                  f"thinkframe_worker_graph_{key} {value}"])
        return ("\n".join(lines) + "\n").encode("ascii")


def token(path):
    with Path(path).open("rb") as stream:
        raw = stream.read(257)
    value = raw.strip()
    if len(raw) == 257 or not re.fullmatch(rb"[A-Za-z0-9_-]{32,256}", value):
        raise ValueError("Invalid metrics token")
    return value


@asynccontextmanager
async def metrics_listener(metrics,load=None,readiness_load=None,graph_load=None):
    if os.getenv("THINKFRAME_WORKER_METRICS_ENABLED") != "true":
        yield
        return
    if len(metrics.kinds) != 1 or metrics.kinds[0] not in PORTS:
        raise RuntimeError("Unsupported metrics worker")
    key = token(os.environ["THINKFRAME_METRICS_TOKEN_FILE"])
    active = set()

    async def request(reader, writer):
        task = asyncio.current_task()
        if len(active) >= 8:
            writer.close()
            return
        active.add(task)
        try:
            async with asyncio.timeout(3):
                raw = await reader.readuntil(b"\r\n\r\n")
                lines = raw[:-4].split(b"\r\n")
                headers = {}
                for line in lines[1:]:
                    name, sep, value = line.partition(b":")
                    if not sep or not re.fullmatch(rb"[A-Za-z0-9-]{1,64}", name) or name.lower() in headers:
                        raise ValueError
                    headers[name.lower()] = value.strip()
                if (lines[0] != b"GET /internal/metrics HTTP/1.1"
                        or b"transfer-encoding" in headers
                        or headers.get(b"content-length", b"0") != b"0"):
                    status, body = b"400 Bad Request", b"Bad request\n"
                elif not hmac.compare_digest(headers.get(b"authorization", b""), b"Bearer " + key):
                    status, body = b"401 Unauthorized", b"Unauthorized\n"
                else:
                    status, body = b"200 OK", metrics.render()
                writer.write(b"HTTP/1.1 " + status + b"\r\nContent-Type: text/plain; version=0.0.4\r\n"
                    b"Cache-Control: no-store\r\nConnection: close\r\nContent-Length: "
                    + str(len(body)).encode("ascii") + b"\r\n\r\n" + body)
                await writer.drain()
        except (ValueError, OSError, TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError):
            pass
        finally:
            writer.close()
            active.discard(task)
            with suppress(OSError, TimeoutError):
                await asyncio.wait_for(writer.wait_closed(), timeout=1)

    server = await asyncio.start_server(request, "127.0.0.1", PORTS[metrics.kinds[0]], limit=8192, backlog=8)
    sample=asyncio.create_task(metrics.observe(load)) if load else None
    readiness=asyncio.create_task(metrics.observe_readiness(readiness_load)) if readiness_load else None
    graph=asyncio.create_task(metrics.observe_graph(graph_load)) if graph_load else None
    try:
        async with server:
            yield
    finally:
        pending = tuple(active)+((sample,) if sample else ())+((readiness,) if readiness else ())+((graph,) if graph else ())
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)

"""Local-only, read-only operator dashboard. No database or provider access."""
import asyncio
from collections import deque
import json
import base64
import hmac
import html
import logging
import math
import os
import re
from contextlib import asynccontextmanager
from pathlib import Path
from tempfile import NamedTemporaryFile
from time import monotonic
from datetime import datetime, timezone

import httpx
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, PlainTextResponse, JSONResponse

from worker_observability import READINESS_FLAGS, READINESS_COUNTS, READINESS_SCOPES, NEURAL_KEYS, OBJECTIVE_KEYS, ROUTE_PLANNING_KEYS, REVIEW_KEYS, token

TARGETS = {"core": 8000, "gateway": 8080, "knowledge": 8061,
           "local": 8062, "workflows": 8063, "gemini": 8064, "speech": 8065, "neural": 8066, "hardware": 8067,
           "training": 8068}
METRIC = re.compile(r"([a-z_][a-z0-9_]*)(?:\{([A-Za-z0-9_=\".,+/{\}:\-]+)\})? ([0-9.eE+\-]+)")
STATUS = re.compile(r'(?:^|,)status="([1-5]xx)"(?:,|$)')
OUTCOME = re.compile(r'(?:^|,)outcome="([A-Za-z_]+)"(?:,|$)')
MAX_BYTES = 512 * 1024
HISTORY_LIMIT = 128 * 1024
ALERT_LIMIT = 64
ALERT_RANK = {"info": 0, "warning": 1, "critical": 2}
ALERT_STATES = {"opened", "cleared", "escalated", "updated"}
GRAPH_DISPLAY_GROUPS = (
    ("graph execution", ("node_queued", "node_running", "node_released", "node_failed", "node_cancelled", "node_reconciliation_required", "node_attempt_erased")),
    ("graph waiting", ("node_waiting_for_dependencies", "node_waiting_for_resources", "node_awaiting_additional_approval", "node_awaiting_release", "node_blocked")),
    ("graph root waits (overlapping)", ("root_wait_waiting_for_dependencies", "root_wait_waiting_for_authorization", "root_wait_waiting_for_resources", "root_wait_awaiting_release")),
    ("graph reservations", ("local_unsettled", "gemini_unsettled", "media_unsettled", "media_history_uncertain")),
    ("graph adaptation", ("proposals_pending", "grants_revoked", "root_partially_completed", "root_expired")),
)


def parse_metrics(raw, name):
    values = {}
    prefix = f"thinkframe_{'worker' if name not in ('core','gateway','hardware') else name}_"
    for line in raw.decode("ascii").splitlines():
        if not line or line.startswith("#"):
            continue
        match = METRIC.fullmatch(line)
        if not match or not match[1].startswith(prefix):
            continue
        metric, labels = match[1], match[2] or ""
        value = float(match[3])
        if not math.isfinite(value) or abs(value) > 1e16 or (value < 0 and metric != "thinkframe_worker_last_poll_age_seconds"):
            raise ValueError("Invalid metric")
        key = (metric, labels)
        if key in values or len(values) >= 4096:
            raise ValueError("Invalid metric set")
        values[key] = value
    # An idle core may not yet have recorded a request, unlike the gateway/worker.
    if not values and name != "core":
        raise ValueError("No metrics")
    if name == "core" and b"# TYPE thinkframe_core_request_seconds histogram" not in raw:
        raise ValueError("Unexpected exporter")
    return values


def total(sample, metric, selector=None, allowed=None):
    return sum(v for (key, labels), v in sample.items() if key == metric and
               (selector is None or ((match := selector.search(labels)) is not None and match[1] in allowed)))


def aggregate(name, values):
    if name=="hardware":
        fields={"cpu_available","memory_available","gpu_available","cpu_logical_count","cpu_busy_percent",
            "memory_total_mib","memory_available_mib","gpu_count","gpu_memory_total_mib","gpu_memory_used_mib",
            "gpu_utilization_mean_percent","gpu_utilization_max_percent"}
        return {metric.removeprefix("thinkframe_hardware_"):number for (metric,label),number in values.items()
                if not label and metric.removeprefix("thinkframe_hardware_") in fields}
    if name in ("core", "gateway"):
        count_metric = "thinkframe_core_request_seconds_count" if name == "core" else "thinkframe_gateway_requests_total"
        time_metric = "thinkframe_core_request_seconds_sum" if name == "core" else "thinkframe_gateway_request_milliseconds_total"
        markers={metric.removeprefix("thinkframe_core_"):int(number)
                 for (metric,label),number in values.items()
                 if not label and metric.startswith(("thinkframe_core_backup_","thinkframe_core_archive_"))}
        return {**markers,"requests": total(values, count_metric),
                "errors": total(values,count_metric,STATUS,{"5xx"}),
                "duration":total(values,time_metric)/(1 if name=="core" else 1000)}
    gauges={metric.removeprefix("thinkframe_worker_ledger_"):int(number)
            for (metric,label),number in values.items() if not label and metric.startswith("thinkframe_worker_ledger_")}
    readiness={metric.removeprefix("thinkframe_worker_readiness_"):int(number)
            for (metric,label),number in values.items() if not label and metric.startswith("thinkframe_worker_readiness_")
            and metric.removeprefix("thinkframe_worker_readiness_") in READINESS_FLAGS|READINESS_COUNTS|{"available"}
            and number.is_integer() and 0<=number<=2**53-1}
    graph={metric.removeprefix("thinkframe_worker_graph_"):int(number)
           for (metric,label),number in values.items() if not label and metric.startswith("thinkframe_worker_graph_")
           and number.is_integer() and 0<=number<=2**53-1}
    return {"ledger":gauges,"readiness":readiness,"graph":graph,"attempts":total(values,"thinkframe_worker_attempts_total"),
            "attention":total(values,"thinkframe_worker_attempts_total",OUTCOME,
                {"FAILED","RECONCILIATION_REQUIRED","OUTCOME_UNKNOWN","LOST","lease_lost","interrupted"}),
            "poll_errors":total(values,"thinkframe_worker_polls_total",OUTCOME,{"unavailable"}),
            "polls":total(values,"thinkframe_worker_polls_total"),
            "active":total(values,"thinkframe_worker_active"),
            "age":total(values,"thinkframe_worker_last_poll_age_seconds"),
            "uptime":total(values,"thinkframe_worker_uptime_seconds")}


async def scrape(client, name, key):
    try:
        async with asyncio.timeout(3):
            async with client.stream("GET", f"http://127.0.0.1:{TARGETS[name]}/internal/metrics",
                                     headers={"Authorization":"Bearer "+key.decode("ascii")}) as response:
                response.raise_for_status()
                raw = bytearray()
                async for chunk in response.aiter_bytes():
                    raw.extend(chunk)
                    if len(raw)>MAX_BYTES:
                        raise ValueError("Metric response too large")
        return aggregate(name,parse_metrics(bytes(raw),name))
    except (TimeoutError,httpx.HTTPError,ValueError,UnicodeError):
        return None


def timer_rows(current):
    for job in ("backup","archive"):
        prefix=job+"_"
        if prefix+"last_completed_seconds" not in current:
            continue
        last=current[prefix+"last_completed_seconds"]
        labels={"failed":"last attempt failed","stale":"no success within 27 hours",
                "overdue":"over two hours","invalid":"marker unavailable"}
        alerts=[msg for key,msg in labels.items() if current.get(prefix+key,1)!=0]
        try:
            when=datetime.fromtimestamp(last,timezone.utc).isoformat() if last else "No recorded completion"
        except (ValueError,OSError,OverflowError):
            when="Invalid timestamp"
            alerts.append("clock unavailable")
        state="Running" if current.get(prefix+"running") else ("Attention" if alerts else "Completed")
        yield (job+" timer",state,when,", ".join(alerts))


def ledger_rows(name,current):
    gauges=current.get("ledger",{})
    if name=="neural":
        if gauges.get("available")!=1 or not NEURAL_KEYS.issubset(gauges):
            yield ("neural retained holds","Unavailable","No complete neural release ledger observation",
                   "Missing coverage is not zero; check the current release migration and worker")
        else:
            unresolved=gauges["neural_unresolved_release"]
            yield ("neural retained holds","Attention" if unresolved else "Current",
                   "; ".join(key.removeprefix("neural_").replace("_"," ")+" "+str(gauges[key]) for key in sorted(NEURAL_KEYS))
                   +". Complete ledger counts. Replacement reasons select one primary blocker per candidate.",
                   "Review unresolved release receipts before replacement" if unresolved else "")
    if name == "local":
        if gauges.get("available") != 1 or not REVIEW_KEYS.issubset(gauges):
            yield ("objective review", "Unavailable", "Review coverage unknown", "")
        else:
            yield ("objective review", "Current",
                   ", ".join(key.removeprefix("objective_").replace("_", " ") + " " + str(gauges[key])
                             for key in sorted(REVIEW_KEYS)),
                   "Retained 24-hour proposals. Ambiguous sources count intakes. Categories overlap.")
        if gauges.get("available") != 1 or not ROUTE_PLANNING_KEYS.issubset(gauges):
            yield ("hosted and graph planning", "Unavailable", "Route observations unavailable", "Coverage unknown")
        else:
            attention = gauges["objective_hosted_uncertain"] or gauges["objective_admission_history_missing"]
            yield ("hosted and graph planning", "Attention" if attention else "Current",
                   ", ".join(key.removeprefix("objective_").replace("_", " ") + " " + str(gauges[key])
                             for key in sorted(ROUTE_PLANNING_KEYS)),
                   "Retained proposals from the last 24 hours. Categories overlap. Unresolved claims include in-flight work.")
        if gauges.get("available") != 1 or not OBJECTIVE_KEYS.issubset(gauges):
            yield ("objective planning", "Unavailable", "No complete 24-hour intake observation",
                   "Objective activity is unknown")
        else:
            duration = gauges["objective_planning_duration_ms"]
            completed = gauges["objective_planning_completed"]
            mean = str(round(duration / completed)) + " ms mean for retained successful evaluations" if completed else "No completed duration observed"
            yield ("objective planning", "Attention" if gauges["objective_planning_interrupted"] else "Current",
                   ", ".join(key.removeprefix("objective_").replace("_", " ") + " " + str(gauges[key])
                             for key in sorted(OBJECTIVE_KEYS) if key != "objective_planning_duration_ms"),
                   "24-hour ledger counts. Blocker categories can overlap. " + mean)
    if gauges.get("available")!=1:
        yield (name+" queue","Unavailable","No fresh ledger sample","Check worker RPC and migration 53000")
        return
    alerts=[]
    if gauges.get("expired"):
        alerts.append("Expired work awaits recovery")
    oldest=gauges.get("oldest_seconds",0)
    if oldest>=60:
        alerts.append("Ready jobs waiting at least one minute")
    if gauges.get("reconciliation") or gauges.get("provider_ambiguous"):
        alerts.append("Review uncertain outcomes before any further dispatch")
    if name=="local":
        waiting=gauges.get("specialist_waiting",0)
        running=gauges.get("specialist_running",0)
        if waiting and not running:
            alerts.append("Specialist work is waiting but no specialist task is running")
        ready=gauges.get("ready",0)
        if ready and not (gauges.get("cpu_routes",0)+gauges.get("gpu_routes",0)):
            alerts.append("Queued local work has no fresh eligible CPU or GPU listener")
    if name=="gemini" and gauges.get("provider_claims",0)>0:
        if not current.get("active") and current.get("age",0)>30:
            alerts.append("Gemini worker has outstanding claims but no active handler and stale polling")
    groups=(("queue",("ready","delayed","oldest_seconds","leased","expired","cancelling","reconciliation")),
            ("devices",("cpu_routes","gpu_routes","cpu_leases","gpu_leases","gpu_devices_in_use")),
            ("specialists",("specialist_waiting","specialist_running")),
            ("provider",("provider_claims","provider_ambiguous")))
    for title,keys in groups:
        items=[key.replace("_"," ")+ " "+str(gauges[key]) for key in keys if key in gauges]
        if title=="devices":
            items.extend(("CPU/GPU lease counts are reservations, not measured utilization",
                          "Lease samples do not establish physical capacity or utilization; see separate optional hardware measurements"))
        if items:
            warnings=alerts if title=="queue" else []
            if title=="specialists":
                warnings=[item for item in alerts if item.startswith("Specialist work")]
            if title=="provider":
                warnings=[item for item in alerts if "Gemini worker" in item or "uncertain outcomes" in item]
            if title=="devices":
                warnings=[item for item in alerts if "no fresh eligible" in item]
            yield (name+" "+title,"Attention" if warnings else "Current",", ".join(items),", ".join(warnings))


def provider_rows(current):
    ready=current.get("readiness",{})
    if ready.get("available")!=1:
        yield ("gemini readiness","Unavailable","No fresh configured-worker readiness sample",
               "Restore the scoped readiness RPC; worker liveness is not provider readiness")
        return
    labels={"runtime_configured":"Worker runtime configured","binding_current":"Exact owner/credential revision binding",
        "credential_evidence_current":"Credential verification evidence","account_evidence_current":"Free-account evidence",
        "billing_evidence_current":"Independent billing attestation","model_evidence_current":"Free-model and policy evidence",
        "catalog_evidence_current":"Fresh model catalog evidence","health_evidence_current":"Independent account health observation",
        "worker_binding_current":"Fresh worker profile binding"}
    for key,label in labels.items():
        value=ready.get(key)
        yield ("gemini "+label,"Current" if value==1 else "Attention" if value==0 else "Unavailable",
               "Current evidence" if value==1 else "Missing, stale or incompatible evidence" if value==0 else "No observation",
               "" if value==1 else "Review scoped provider evidence before dispatch")
    for scope in READINESS_SCOPES:
        requests=ready.get(scope+"_requests_remaining")
        tokens=ready.get(scope+"_tokens_remaining")
        available=requests is not None and tokens is not None
        bound=ready.get("input_upper_bound")
        sufficient=available and bound is not None and requests>0 and tokens>=bound+1
        yield ("gemini "+scope+" quota","Current" if sufficient else "Attention" if available else "Unavailable",
            f"{requests} requests; {tokens} reserved-token headroom" if available else "No unique current quota window",
            "" if sufficient else "Check quota window and requested input/output allowance")
    headroom=ready.get("minimum_request_headroom")
    yield ("gemini minimum headroom","Current" if headroom==1 else "Attention" if headroom==0 else "Unavailable",
        "One request with one output token only; not authorization or a guarantee of a larger request",
        "" if headroom==1 else "Review all four quota windows and account remaining requests")


def graph_rows(current):
    values=current.get("graph",{})
    required={"window_hours","sampled","roots_total","unavailable","truncated",
              "recent_roots","older_unsettled","unsettled_total","sampled_unsettled","sampled_older",
              "reconciliation_required_total","older_reconciliation_required","history_unresolved_total"}
    required.update(key for _,keys in GRAPH_DISPLAY_GROUPS for key in keys)
    if (values.get("available")!=1 or not required.issubset(values)
            or values.get("window_hours")!=24
            or not 0<=values.get("unavailable",-1)<=values.get("sampled",-1)<=min(16,values.get("roots_total",-1))
            or values.get("roots_total")!=values.get("recent_roots",-1)+values.get("older_unsettled",-1)
            or not 0<=values.get("older_unsettled",-1)<=values.get("unsettled_total",-1)<=values.get("roots_total",-1)
            or not 0<=values["history_unresolved_total"]<=values["reconciliation_required_total"]<=values["unsettled_total"]
            or not 0<=values["older_reconciliation_required"]<=min(values["older_unsettled"],values["reconciliation_required_total"])
            or values["reconciliation_required_total"]-values["older_reconciliation_required"]>values["recent_roots"]
            or values.get("sampled")!=min(16,values.get("roots_total",-1))
            or values.get("sampled_unsettled")!=min(values.get("sampled",-1),values.get("unsettled_total",-1))
            or values.get("sampled_older")!=min(values.get("sampled",-1),values.get("older_unsettled",-1))
            or values.get("truncated")!=int(values.get("roots_total",0)>values.get("sampled",0))):
        yield ("workflows graph","Unavailable","No fresh bounded graph observation",
               "Check the workflow observer and forward migrations 15002700/15003100; missing retained-work coverage is not zero work")
        return
    coverage=(f"{values['roots_total']} retained candidate roots: {values['recent_roots']} from the last "
              f"{values['window_hours']} hours and {values['older_unsettled']} older with unsettled work. "
              f"{values['sampled']} sampled, including {values['sampled_unsettled']} unsettled and {values['sampled_older']} older; "
              f"{values['unavailable']} projections unavailable. "
              +("Detailed figures cover a bounded sample" if values["truncated"] else "All candidate roots selected"))
    incomplete=bool(values.get("truncated") or values.get("unavailable"))
    yield ("workflows graph coverage","Incomplete" if incomplete else "Current",coverage,"")
    retained=(f"{values['unsettled_total']} candidate roots retain active attempts, unsettled reservations or unresolved execution evidence; "
              f"{values['older_unsettled']} are older than 24 hours. These are complete root counts, not hardware or token usage.")
    yield ("workflows graph retained work","Attention" if values["older_unsettled"] else "Current",retained,
           "Older objectives retain unsettled work; review their leases, reservations and receipts" if values["older_unsettled"] else "")
    reconciliation=(f"{values['reconciliation_required_total']} retained roots require reconciliation; "
                    f"{values['older_reconciliation_required']} are older than 24 hours; "
                    f"{values['history_unresolved_total']} have explicitly unresolved historical proof. "
                    "These are complete candidate counts, not sampled node figures.")
    yield ("workflows graph reconciliation","Attention" if values["reconciliation_required_total"] else "Current",reconciliation,
           "Review uncertain outcomes before any further dispatch" if values["reconciliation_required_total"] else "")
    synthesis=("limited_final","missing_history","citation_gap","registered_parts","continuation_pending")
    available=values["sampled"]-values["unavailable"]
    if values.get("synthesis_coverage")!=1 or any(
            not 0<=values.get(key,-1)<=available*(8 if key=="registered_parts" else 1) for key in synthesis):
        yield ("workflows synthesis","Unavailable","No current release coverage",
               "Check the graph observer and migration 20261216001800")
    else:
        detail="Sampled projections · "+", ".join(key.replace("_"," ")+" "+str(values[key]) for key in synthesis)
        issue="Prior release unavailable. Preserve receipts and review retention before continuing." if values["missing_history"] else ""
        yield ("workflows synthesis","Attention" if issue else "Incomplete" if incomplete else "Current",detail,issue)
    for title,keys in GRAPH_DISPLAY_GROUPS:
        detail="Sampled projections: "+", ".join(key.replace("_"," ")+" "+str(values.get(key,0)) for key in keys)
        warnings=[]
        if title=="graph execution" and values.get("node_reconciliation_required",0):
            warnings.append("Review uncertain outcomes before any further dispatch")
        if title=="graph waiting" and values.get("node_waiting_for_resources",0):
            warnings.append("Graph operations are waiting for resource capacity")
        if title=="graph reservations" and values.get("media_history_uncertain",0):
            warnings.append("Retained media usage is uncertain; preserve outstanding reservations")
        # Approval, revoked grants and pending proposals are normal governance
        # states. Metrics never authorize them or manufacture an alert failure.
        yield ("workflows "+title,"Attention" if warnings else "Incomplete" if incomplete else "Current",detail,"; ".join(warnings))


def alert_metadata(service,status,detail,issue):
    if status=="Unavailable":
        return ("critical","restore authenticated telemetry; inspect the exporter, worker and applicable pressure/readiness migration")
    if service.startswith("gemini ") and ("scoped provider evidence" in issue or "quota window" in issue):
        return ("warning","review the exact configured credential, independent attestations and current quota windows; do not dispatch from metrics")
    if "uncertain outcomes" in issue or "Expired work" in issue:
        return ("critical","inspect the durable lease or provider receipt; reconcile uncertain effects before dispatch")
    if "Older objectives retain unsettled work" in issue:
        return ("warning","review retained objective leases and independent settlement receipts; preserve unresolved reservations and never replay uncertain effects")
    if "no fresh eligible CPU or GPU listener" in issue:
        return ("critical","restore a registered eligible listener or release the queued work")
    if "Specialist work is waiting" in issue:
        return ("warning","inspect specialist worker availability, queue admission and resource reservations")
    if "at least one minute" in issue:
        match=re.search(r"oldest seconds ([0-9]+)",detail)
        return ("critical" if match and int(match[1])>=300 else "warning",
                "inspect queue consumers, admission limits and oldest ready work")
    if "polling stalled" in issue or "Attempt requires operator attention" in issue or "stale polling" in issue:
        return ("critical","inspect worker logs and the fenced job receipt; do not replay uncertain effects")
    if issue:
        return ("warning","inspect the named service and its current operational evidence")
    return (None,None)


def read_alert_history(path):
    try:
        with path.open("rb") as source:
            raw = source.read(HISTORY_LIMIT + 1)
    except FileNotFoundError:
        if not path.parent.is_dir():
            raise
        return None
    if len(raw) > HISTORY_LIMIT:
        raise ValueError("Invalid alert history size")
    snapshot = json.loads(raw)
    if (not isinstance(snapshot, dict) or set(snapshot) != {"events", "active"}
            or not all(isinstance(snapshot[key], list) and len(snapshot[key]) <= ALERT_LIMIT for key in snapshot)):
        raise ValueError("Invalid alert history")
    for key, required in (
            ("events", {"time", "state", "service", "reason", "severity", "action"}),
            ("active", {"service", "reason", "severity", "action"})):
        for record in snapshot[key]:
            if (not isinstance(record, dict) or set(record) != required
                    or any(not isinstance(value, str) or len(value) > 1024 for value in record.values())
                    or record["severity"] not in ALERT_RANK
                    or key == "events" and record["state"] not in ALERT_STATES):
                raise ValueError("Invalid alert history record")
    active = {(row["service"], row["reason"]): {"severity": row["severity"], "action": row["action"]}
              for row in snapshot["active"]}
    if len(active) != len(snapshot["active"]):
        raise ValueError("Invalid duplicate active alert")
    return snapshot["events"], active


def write_alert_history(path, events, active):
    payload = json.dumps({
        "events": events,
        "active": [{"service": service, "reason": reason, **metadata}
                   for (service, reason), metadata in sorted(active.items())],
    }, separators=(",", ":")).encode()
    if len(payload) > HISTORY_LIMIT or len(active) > ALERT_LIMIT:
        raise ValueError("Alert snapshot exceeds history bounds")
    temporary = None
    try:
        with NamedTemporaryFile(dir=path.parent, prefix=".alerts-", delete=False) as target:
            temporary = Path(target.name)
            target.write(payload)
            target.flush()
            os.fsync(target.fileno())
        temporary.replace(path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def hardware_rows(current):
    if current is None:
        yield ("hardware","Unavailable","No authenticated measurement","Restore the optional local hardware exporter")
        return
    groups=(("cpu","CPU (kernel scope)",("cpu_logical_count","cpu_busy_percent")),
            ("memory","Host memory (kernel scope)",("memory_total_mib","memory_available_mib")),
            ("gpu","Visible NVIDIA GPU devices",("gpu_count","gpu_memory_total_mib","gpu_memory_used_mib",
                "gpu_utilization_mean_percent","gpu_utilization_max_percent")))
    for key,title,fields in groups:
        if current.get(key+"_available")!=1 or any(field not in current for field in fields):
            yield ("hardware "+title,"Unavailable","Measurement absent or stale","")
        else:
            detail="; ".join(field.replace("_"," ")+" "+format(current[field],".2f") for field in fields)
            yield ("hardware "+title,"Measured",detail+"; not a reservation or admission guarantee","")


def describe(name, current, prior):
    if current is None:
        return "Unavailable", "No authenticated metric sample", "Exporter unavailable"
    if prior is None:
        return "Ready", "Baseline collected; refresh for interval changes", ""
    if name in ("core","gateway"):
        keys=("requests","errors","duration")
        if any(current[k]<prior[k] for k in keys):
            return "Ready","Counters reset; collecting new baseline",""
        n=current["requests"]-prior["requests"]
        errors=current["errors"]-prior["errors"]
        mean=(current["duration"]-prior["duration"])/n if n else 0
        alert=[]
        if n>=10 and errors/n>=0.05:
            alert.append("5xx ratio at least 5%")
        if n>=10 and mean>=2:
            alert.append("Mean request latency at least 2 s")
        return "Ready",f"{n:.0f} requests; {errors:.0f} server errors; {mean:.3f} s mean", "; ".join(alert)
    keys=("attempts","attention","poll_errors","polls","uptime")
    if any(current[k]<prior[k] for k in keys):
        return "Ready","Worker restarted; collecting new baseline",""
    attempts=current["attempts"]-prior["attempts"]
    attention=current["attention"]-prior["attention"]
    errors=current["poll_errors"]-prior["poll_errors"]
    alerts=[]
    if attention:
        alerts.append("Attempt requires operator attention")
    if errors:
        alerts.append("Database polling unavailable during interval")
    if not current["active"] and current["age"]>30:
        alerts.append("Idle worker polling stalled")
    return "Ready",f"{attempts:.0f} attempts; {current['active']:.0f} active; {errors:.0f} poll errors","; ".join(alerts)


async def collect(app):
    async with httpx.AsyncClient(trust_env=False,follow_redirects=False,timeout=3) as client:
        results=await asyncio.gather(*(scrape(client,n,app.state.scrape_key) for n in app.state.names))
    view=[]
    for name,current in zip(app.state.names,results):
        if name=="hardware":
            view.extend(hardware_rows(current))
            continue
        view.append((name,*describe(name,current,app.state.previous.get(name))))
        if name=="core" and current is not None:
            view.extend(timer_rows(current))
        elif name!="gateway" and current is not None:
            view.extend(ledger_rows(name,current))
            if name=="gemini":
                view.extend(provider_rows(current))
            if name=="workflows":
                view.extend(graph_rows(current))
    app.state.previous={n:r for n,r in zip(app.state.names,results) if r is not None}
    app.state.view=view
    app.state.sampled=monotonic()
    app.state.observed_at=datetime.now(timezone.utc).isoformat()
    issues={}
    for name,status,detail,issue in view:
        severity,action=alert_metadata(name,status,detail,issue)
        if severity:
            issues[(name,issue or "exporter unavailable")]={"severity":severity,"action":action}
    # Missing telemetry is never interpreted as recovery of outstanding alerts.
    missing={name.split()[0] for name,status,_,_ in view if status in {"Unavailable","Incomplete"}}
    observed_issues={name for name,status,_,issue in view if issue and status not in {"Unavailable","Incomplete"}}
    for key,metadata in app.state.issues.items():
        if key[0].split()[0] in missing and key[0] not in observed_issues:
            issues.setdefault(key,metadata)
    previous=app.state.issues
    logger=logging.getLogger("thinkframe.ops.alerts")
    now=monotonic()
    app.state.last_notified={key: notice for key,notice in app.state.last_notified.items()
                             if now-notice[0]<300}
    for key in sorted(set(previous)|set(issues)):
        before=previous.get(key)
        after=issues.get(key)
        if before==after:
            continue
        state=("opened" if before is None else "cleared" if after is None else
               "escalated" if ALERT_RANK[after["severity"]]>ALERT_RANK[before["severity"]] else "updated")
        metadata=after or before
        event={"time":app.state.observed_at,"service":key[0],"state":state,
               "severity":metadata["severity"],"reason":key[1],"action":metadata["action"]}
        app.state.events.appendleft(event)
        # Only a new severity high can bypass a live cooldown. Clear/reopen
        # cycles still enter history even when journal delivery is suppressed.
        last=app.state.last_notified.get(key)
        severity=ALERT_RANK[metadata["severity"]]
        if last is None or state=="escalated" and severity>last[1]:
            line=json.dumps(event,separators=(",",":"))
            if metadata["severity"]=="critical":
                logger.error(line)
            else:
                logger.warning(line)
            app.state.last_notified[key]=(now,severity)
    app.state.issues=issues
    if app.state.history_path is not None and (previous!=issues or not app.state.history_available):
        try:
            await asyncio.to_thread(write_alert_history, app.state.history_path, list(app.state.events), issues)
            app.state.history_available=True
        except (OSError, ValueError):
            app.state.history_available=False


async def monitor(app):
    while True:
        try:
            await collect(app)
        except Exception:
            # Leave the previous sample timestamp unchanged.
            print('{"service":"operations","state":"collection_failed"}',flush=True)
        await asyncio.sleep(15)


@asynccontextmanager
async def lifespan(app):
    names=os.getenv("THINKFRAME_OPS_WORKERS","").split(",")
    names=[n.strip() for n in names if n.strip()]
    if len(set(names))!=len(names) or not set(names)<=set(TARGETS)-{"core","gateway"}:
        raise RuntimeError("Invalid worker selection")
    app.state.names=("core","gateway",*names)
    app.state.scrape_key=token(os.environ["THINKFRAME_METRICS_TOKEN_FILE"])
    app.state.operator_key=token(os.environ["THINKFRAME_OPS_TOKEN_FILE"])
    if hmac.compare_digest(app.state.scrape_key,app.state.operator_key):
        raise RuntimeError("Operator and scrape tokens must differ")
    app.state.observed_at=None
    history_dir=os.getenv("THINKFRAME_OPS_HISTORY_DIR")
    app.state.history_path=Path(history_dir)/"alerts.json" if history_dir else None
    app.state.history_available=False
    events, issues = [], {}
    if app.state.history_path is not None:
        try:
            retained = await asyncio.to_thread(read_alert_history, app.state.history_path)
            if retained is not None:
                events, issues = retained
                app.state.history_available=True
        except (OSError, ValueError, RecursionError):
            pass
    app.state.events=deque(events,maxlen=ALERT_LIMIT)
    app.state.issues=issues
    app.state.last_notified={}
    app.state.previous={}
    app.state.view=[]
    app.state.sampled=0.0
    task=asyncio.create_task(monitor(app))
    try:
        yield
    finally:
        task.cancel()
        await asyncio.gather(task,return_exceptions=True)


app=FastAPI(lifespan=lifespan,docs_url=None,redoc_url=None,openapi_url=None)


@app.get("/internal/alerts",response_class=JSONResponse)
@app.get("/",response_class=HTMLResponse)
async def dashboard(request: Request):
    headers={"Cache-Control":"no-store","X-Content-Type-Options":"nosniff",
             "Referrer-Policy":"no-referrer","X-Frame-Options":"DENY",
             "Content-Security-Policy":"default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"}
    if request.client is None or request.client.host!="127.0.0.1" or request.headers.get("host")!="127.0.0.1:8060" or request.url.query:
        return PlainTextResponse("Forbidden",403,headers=headers)
    auth=request.headers.getlist("authorization")
    expected=b"Basic "+base64.b64encode(b"operator:"+app.state.operator_key)
    if len(auth)!=1 or not hmac.compare_digest(auth[0].encode(),expected):
        return PlainTextResponse("Operator authentication required",401,
            headers={**headers,"WWW-Authenticate":'Basic realm="ThinkFrame local operations", charset="UTF-8"'})
    stale=not app.state.sampled or monotonic()-app.state.sampled>45
    history_state=("session_only" if app.state.history_path is None else
                   "durable" if app.state.history_available else "unavailable")
    if request.url.path=="/internal/alerts":
        return JSONResponse({"sampled_at":app.state.observed_at,"stale":stale,"history_state":history_state,
            "active":[{"service":name,"reason":issue,"severity":metadata["severity"],"action":metadata["action"]}
                      for (name,issue),metadata in sorted(app.state.issues.items())],
            "transitions":list(app.state.events)},headers=headers,status_code=503 if stale else 200)
    alert_by_service={}
    for (service,reason),metadata in app.state.issues.items():
        item=metadata["severity"].upper()+": "+reason
        alert_by_service[service]=alert_by_service.get(service,[])+[item]
    rows="".join("<tr>"+"".join("<td>"+html.escape(str(value))+"</td>" for value in
        (row[0],row[1],row[2],"; ".join(alert_by_service.get(row[0],[])) or row[3]))+"</tr>"
        for row in app.state.view)
    if stale:
        rows='<tr><td colspan="4">Snapshot unavailable or stale. Do not infer recovery.</td></tr>'+rows
    transitions="".join("<li>"+html.escape(" · ".join(event.values()))+"</li>" for event in app.state.events)
    history_label={"session_only":"Session history", "durable":"Durable history",
                   "unavailable":"History storage unavailable"}[history_state]
    return HTMLResponse("""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width"><title>ThinkFrame operations</title>
<style>body{font:16px system-ui,sans-serif;margin:2rem;color:#172033;background:#f7f8fa}
main{max-width:70rem;margin:auto}table{border-collapse:collapse;width:100%;background:white}
td,th{text-align:left;padding:.8rem;border-bottom:1px solid #d7dce3}
a{color:#174ea6}p{line-height:1.5}div{overflow-x:auto}</style>
<main><h1>ThinkFrame operations</h1><p>Authenticated local metrics only. Ready means the exporter responded,
not that inference, database writes, or external services are verified.</p>
<p><a href="/">Refresh snapshot</a> · Collected every 15 seconds</p>
<div><table><thead><tr><th>Service</th><th>Exporter</th><th>Current gauges and interval changes</th><th>Alerts</th></tr></thead><tbody>"""
        +rows+"""</tbody></table></div><p>Thresholds: 5% server errors or 2-second mean latency over at least 10 requests;
worker attempt and poll failures; idle polling stalled after 30 seconds. Device figures distinguish registered routes, active reserved leases and occupied devices. Physical capacity and hardware utilization are unavailable unless separately measured. Alert transitions are deduplicated by service and reason, retained in a bounded 64-event history and reported to the local journal with severity. Missing telemetry never clears an existing alert. Timer timestamps reflect local command exits only. Archive contents and recovery require independent evidence. No external alert delivery.</p><h2>Recent alert changes</h2><p>"""+history_label+"""</p><ul>"""+transitions+"""</ul></main></html>""",headers=headers)

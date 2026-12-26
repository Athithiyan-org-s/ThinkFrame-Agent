# Polyglot operations runbook

All runtime flags are default off unless documented. No production hosting is approved.

## Runtime visibility

The core and Go gateway expose private, token-protected /internal/metrics on their own loopback listener. Mount a distinct operator-owned random token file; never place the token in a browser or public environment variable. Core latency histogram labels are bounded route templates/method/status class, not raw paths, IDs, prompts, tokens, query values or user data. Go tracks request status classes and elapsed time. Worker logs contain job kind, outcome and aggregate duration only. The metric counters reset on process restart and do not constitute durable usage or billing evidence. Authoritative quota/usage/recovery remains PostgreSQL.

Suggested alerts: elevated 5xx or sustained capacity denial; increasing worker failure/reconciliation_required outcomes; health/readiness failure; prolonged unknown provider cost; storage exhaustion. Route-specific latency and alert thresholds depend on an approved environment. Configure external scraper and alert destinations separately; none are deployed.

## Incident response

1. Disable the affected feature flag; do not route uncertain writes through a fallback.
2. Preserve PostgreSQL ledger/job fence state; distinguish unknown outcome from a denied call.
3. Revoke/rotate affected credential bindings through the approved account workflow; never copy raw secrets into incident logs.
4. Inspect redacted metrics and durable recovery records in an authorized environment.
5. Restore a previous reviewed immutable application image if needed; schema/data restoration requires a separately approved plan.
6. Resume only after owner authorization and appropriate acceptance.

## Local deployment

Use Compose or the Terraform local module, never both for the same host ports. Optional gRPC, coordination, tools, semantic and local AI profiles require their documented dependencies and operator-owned assets. Host networking is local-only; remote production ingress, network policies, certificate issuance, secret-store integration, backups and alert delivery are separate hosting decisions.

## Redis display observations

Redis may cache only the local model's ready/unavailable display observation
for five seconds after current caller and workspace authorization. Enable
Redis and supply THINKFRAME_REDIS_CACHE_REVISION as an approved nonsecret
deployment digest; change it when the model/configuration is replaced.
Cache keys separate the environment, database origin, deployment generation,
and hashed workspace. A manual fresh request bypasses the cache; Redis
unavailability returns to the live health probe. No execution path uses
this cache for routing, admission, quota, permissions or cost verification.

## Rust pure-tool exchange boundary

The serial isolated tool listener uses one monotonic two-second budget across
frame header, payload, bounded pure execution and response delivery. A partial
read or write does not renew that budget. Requests require canonical UUID
invocation IDs and the existing small allowlist and byte limits. No arbitrary
filesystem, shell, dynamic code or network operation is introduced. The
container's process, CPU, memory, network and capability isolation remain
required. This does not constitute escape-resistance or platform acceptance.

## Local direct token stream

The Python-rendered and retained React clients offer actual text deltas for
direct, unsaved local chat. The local model must already be explicitly
configured; hosted inference, durable chat, context-assisted and team paths
are unchanged. The client accepts only the request/workspace-bound sequence
and a terminal result matching all received text and bounded token usage.
Cancellation closes the fetch and propagates to the core/model connection.
There is no automatic retry or provider fallback; interrupted output is
discarded. Authorization is checked before start, periodically during
delivery and before terminal accounting. Previously delivered bytes cannot
be revoked, and an in-flight GPU kernel may finish before cancellation takes
effect. The HTTP/gRPC gateway uses its existing local-AI, write and streaming
gates. This is not a hosted provider stream, an accounting receipt, or
verified runtime acceptance.

### Local operations dashboard and worker metrics

The optional `compose.metrics.yaml` operations profile exposes a loopback-only
read-only dashboard at `http://127.0.0.1:8060/`. Provision two distinct
operator-generated 32–256 character URL-safe random token files readable by
UID 65532, outside version control. Use the scrape token for the core and
gateway exporters and the separate operations token as the browser Basic
authentication password (username `operator`). Do not expose this endpoint
over a network, reverse proxy, or public tunnel. Configure
`THINKFRAME_OPS_WORKERS` as a comma-separated subset of
`knowledge,local,workflows,gemini,speech`. Include the matching
`compose.metrics.knowledge.yaml`, `compose.metrics.local.yaml`,
`compose.metrics.workflows.yaml`, `compose.metrics.gemini.yaml` or `compose.metrics.speech.yaml` only
alongside its existing worker service/profile overlay. Worker exporters listen
on fixed loopback ports 8061–8065 respectively, and require the scrape token.
No new worker or provider is enabled by the dashboard. Metrics contain fixed
kinds and outcome labels, never request data or tenant identifiers. Worker
attempts include lease and reconciliation outcomes, not exactly-once completion
counts. Scrapes are bounded and failures surface as unavailable. Alerts compare
successive samples, and restart clears the sample baselines. Local journal
notifications have a five-minute per-alert cooldown. A higher severity can
notify immediately within the cooldown. No external alert delivery is configured.

To retain active alerts and the latest 64 transitions across operations
restarts, provision a dedicated private directory writable by UID 65532.
Set `THINKFRAME_OPS_HOST_HISTORY_DIR` to that directory and include
`compose.metrics.history.yaml` with the operations profile. The local
Terraform equivalent is `operations_history_directory`. The dashboard's
authenticated `/internal/alerts` response reports history as durable,
session-only or unavailable. The optional file stores operator alert history.
PostgreSQL still owns execution and accounting.

The workflow exporter also has a bounded private graph observation source after
migration15001500. It reuses the existing listener and dashboard, publishes no
tenant or task identifiers, and labels incomplete coverage explicitly. See
[Private graph observations](GRAPH_OBSERVABILITY.md) for the sampling window,
reservation/receipt distinctions and alert recovery behavior. It does not
activate any model, queue, permission or external notification service.

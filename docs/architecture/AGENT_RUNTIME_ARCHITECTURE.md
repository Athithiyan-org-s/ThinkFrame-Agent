# Agent Runtime

Status: Mandatory target under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md).

## Decision

Custom bounded Python runtime/state machine, as specified in ADR-004 and ADR-007. Persist runs and steps. Phase 10 uses the custom Python engine and agent SDKs; Phase 13 requires LangGraph graph/DAG, checkpoint and interrupt/resume orchestration behind independent policy.

```mermaid
flowchart TD
 Start[Create run] --> Validate[Validate version, grants, budget]
 Validate --> Model[Model proposes action]
 Model --> Schema[Validate tool arguments]
 Schema --> Policy{Independent policy}
 Policy -->|Deny| Denied[Record denial]
 Policy -->|Read allowed| Execute[Scoped handler]
 Policy -->|Approval| Wait[Persist approval and pause]
 Policy -->|Finish| Done[Persist result]
 Execute --> Trace[Persist step and trace]
 Trace --> Limits{Limits/cancel?}
 Limits -->|Continue| Model
 Limits -->|Stop| Stop[Terminate]
 Wait --> Resume[Resume after decision]
 Resume --> Model
```

Run fields: workspace/owner, pinned agent version, model/connection ref, objective/context ref, status, step count, worker ID, lease/heartbeat, attempts, cancellation, max steps/deadline/token/cost/concurrency, reservation, idempotency and trace IDs.

Step fields: sequence/type, input/output refs, model/tool/version, status/timing, usage/cost, approval ref, retry count. Sensitive artifacts stored separately with access/retention; traces avoid secrets.

MVP: load version → bounded context → model → validate tool → allowlist/grant/risk → read-only tool or exact-action approval → execute once idempotently → persist/audit → check stop conditions → settle budget.

Invariants: model output never grants permissions; typed/versioned/scoped tools; policy independent of prompts; side effects require approval bound to canonical action hash and expiry; fail closed; cancellation between steps; hard step/time/token/cost/concurrency/recursion limits; no unrestricted shell/code/browser/computer-use/URL fetching in MVP; prompt injection cannot change policy.

Tool definition: stable ID/version, input/output schemas, risk, permission scope, timeout and approval policy. Model descriptions are not permissions. Handler receives validated input and scoped context.

Memory: explicit conversation/run context only, no silent persistent writes. Later Memory/Knowledge adds consent, scope, provenance, retention/deletion.

Custom runtime is transparent but maintained in-house. LangGraph adds graph/checkpoint features but coupling. Provider agent SDKs cannot bypass policy.

Tests: fake model/tools, state transitions, malformed calls, injection, tenant denial, budgets, cancellation/timeouts, approval replay/parameter mutation, duplicate delivery and recovery.

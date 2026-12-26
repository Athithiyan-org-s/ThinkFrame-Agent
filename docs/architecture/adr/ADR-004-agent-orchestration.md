# ADR-004: Agent Runtime

Status: Accepted direction; implementation pending migration gates.

[ADR-009](ADR-009-autonomous-adaptive-intelligence.md) refines this runtime into the autonomous adaptive core: a single-agent fast path and dynamic, policy-validated collaboration, not mandatory fixed agent sequences. Preserve the constraints below.

Decision: replace the 2026-11-28 TypeScript-first runtime target with a
bounded Python runtime and durable workers. Preserve all existing TypeScript
drafts as migration references until behavioral parity is demonstrated.

The platform owns versioned agent definitions, provider-independent contracts,
persisted runs and steps, tool scopes, approvals, budgets, timeouts,
cancellation, idempotency, retry limits, output validation and audit traces.
LangGraph is mandatory for Phase 13 multi-agent orchestration behind ports, not the authorization or execution boundary. Phase 10 requires the custom Python engine and agent SDKs. No unrestricted shell, browser,
code execution or model-controlled authorization.

PyTorch and Transformers are required for Phase 17 local model/training, not for API-based agents. C++ and CUDA inference engines are integrated through
isolated interfaces. No model inference or new tool execution is enabled by
this architecture migration.

See [Python-first migration](../PYTHON_FIRST_MIGRATION.md).

[ADR-008](ADR-008-mandatory-polyglot-stack.md) governs the mandatory target.

## Structured plan validation

The Phase 10 version 1 graph accepts up to 25 named tasks, action identifiers and explicit dependencies. Python validates the full graph before selecting ready tasks in declaration order. Execution authorization, durable claims and approvals remain with the dispatcher. This bounded Phase 10 slice does not replace the mandatory Phase 13 LangGraph implementation or satisfy its durable branching and interrupt/resume acceptance.

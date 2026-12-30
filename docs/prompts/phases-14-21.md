# Sequential implementation prompts — Phases 14–21

Run one phase at a time. Follow AGENTS.md and the prompt-stage checklist. The owner-approved [mandatory technology stack](../architecture/TECH_STACK_FINAL.md) and [ADR-008](../architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern all work. Do not substitute core technologies without explicit approval. Preserve existing features until verified parity; no live credentials, paid usage, hosted changes, merging or deployment without approval.

## Phase 14 — Workflow automation

**Mandatory stack and exit scope:** Python/Go workers, Redis cache/dispatch, PostgreSQL authoritative fenced queue/outbox; React editor and restart recovery.

Implement a visual node editor with typed nodes and edges, validation, draft/published versions, manual/schedule/webhook triggers, AI/model/agent/tool/HTTP/condition/loop/data/file/approval/notification/output nodes. Execute only on Python/Go durable workers with Redis coordination and PostgreSQL authority. Persist execution and node states, retries, idempotency keys, timeout, cancellation, pause/resume, recovery, and logs. Validate graph cycles and unsafe configurations. Test workflow resumption after simulated worker failure.

## Phase 15 — Research, coding, documents, and data modules

**Mandatory stack and exit scope:** Python research/coding/document/data services, React/TypeScript UI and Rust isolation; reuse authorized tools and memory.

Implement specialized modules using the shared provider gateway, tools, knowledge, and agent runtime:

- Research: search, source review, evidence summary, citations, report export.
- Coding: repository context, code explanation, debugging, refactoring, review, tests; require explicit permission before writing to repositories or executing commands.
- Documents: create, summarize, rewrite, translate, analyze, export.
- Data: CSV/XLSX upload, schema preview, analysis, SQL assistance, charting, export.

Clearly label source provenance and uncertainty. Sandbox untrusted file parsing and code execution. Provide end-to-end tests and graceful unsupported-capability states.

## Phase 16 — Creative, audio, and video

**Mandatory stack and exit scope:** Python capability-gated media jobs, Python/Go workers, Rust isolation; no unsupported Gemini functions or hidden provider fallback.

Build capability-aware image, audio, and video modules. Support generation or processing only through verified provider adapters. Include prompt/configuration forms, job lifecycle, progress, cancellation, outputs/assets, history, export, usage, and cost where available. Never show unsupported operations as available. Validate file types and size, scan/process in isolated workers, and apply quotas.

## Phase 17 — Local AI and hybrid routing

**Mandatory stack and exit scope:** C++/Python llama.cpp and PyTorch inference, Python PyTorch/Transformers training, C++/NVIDIA CUDA GPU execution; isolated CPU/GPU builds, data permissions and privacy.

Implement isolated llama.cpp/C++/Python and PyTorch local inference, PyTorch/Transformers training and C++/CUDA GPU workloads. Verify model provenance, consent, resource bounds and CPU/GPU builds. Validate endpoint reachability, discover models, expose supported capabilities, monitor health, and handle local disconnection. Implement local-only, cloud-preferred, local-preferred, hybrid, cost-aware, capability-aware, and privacy-aware routing. Do not silently send local-only data to a cloud provider. Treat the local server as a trusted endpoint only after user configuration and validation.

## Phase 18 — Integrations and marketplace foundations

**Mandatory stack and exit scope:** Python integration services and workers, Go ingress, Rust sandbox, encrypted credentials and scoped OAuth.

Implement secure integration framework: OAuth authorization/callback/state validation, minimal scopes, token refresh, disconnect/revoke, encrypted credential references, webhook signature validation, sync jobs, and error reporting. Start with one integration selected by user value. Marketplace metadata must include publisher, version, permissions, data access, risk, review status, and update history. Do not execute arbitrary marketplace code directly in the application server. Use sandboxing and explicit installation approval.

## Phase 19 — Organizations, analytics, and billing

**Mandatory stack and exit scope:** Python/SQL domain and usage services, Redis cache, Go ingress limits, Next.js dashboards; no payment without approval.

Implement team roles, shared resources, seat/membership controls, budgets, usage events, provider/model/agent/workflow analytics, cost reports, alerts, and audit views. Reconcile displayed metrics to persisted usage events. Record pricing source and effective dates; costs may be estimates when provider billing data is unavailable. Build subscription abstractions, but do not charge a real card or create a real subscription until payment provider, pricing, legal requirements, and explicit approval are finalized.

## Phase 20 — Desktop and mobile

**Mandatory stack and exit scope:** Tauri/TypeScript/Rust desktop; Swift/SwiftUI Apple; Kotlin/Jetpack Compose Android; versioned API and actual platform builds.

Implement Tauri desktop with TypeScript/Rust, Apple Swift/SwiftUI, and Android Kotlin/Jetpack Compose. Reuse API contracts and shared business logic where practical. Implement secure auth/session, chat, model selection, conversations, approvals, notifications, file/camera input, and local gateway access where supported. Add native permissions and platform-specific secure storage. Test actual builds and core smoke paths on each target; distinguish simulator checks from physical-device verification.

## Phase 21 — Security, reliability, and release

**Mandatory stack and exit scope:** Docker, Terraform/HCL, Bash/YAML and GitHub Actions; all mandatory layers verified, security/performance/restore and approved rollout.

Perform threat-model-driven review of auth, RLS, storage, API, provider secrets, OAuth, uploads, parsing, vector retrieval, agent execution, tool permissions, workflow engine, SSRF, prompt injection, code execution, browser automation, cost abuse, rate limiting, logs, backup, and recovery.

Add security tests for horizontal/vertical privilege escalation, cross-tenant leaks, prompt injection, malicious files, unsafe URLs, token leakage, replay, infinite loops, and budget bypass. Add observability, alerts, backup/restore procedure, deployment and rollback guides, performance and accessibility checks. Fix critical/high findings or document explicit risk acceptance. Do not call the service production-ready without recorded verification.

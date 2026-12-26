# Sequential implementation prompts — Phases 08–15

Run one phase at a time. Follow AGENTS.md and the prompt-stage checklist. The owner-approved [mandatory technology stack](../architecture/TECH_STACK_FINAL.md) and [ADR-008](../architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern all work. Do not substitute core technologies without explicit approval. Preserve existing features until verified parity; no live credentials, paid usage, hosted changes, merging or deployment without approval.

## Phase 08 — AI Chat

**Mandatory stack and exit scope:** Python conversation engine and streaming, Gemini BYOK, PostgreSQL persistence and Next.js UI; cancellation/reconnect.

Implement persistent conversations, messages, folders, search, pin/archive/rename/delete, model selection, streaming, stop/cancel, markdown, code highlighting, edit/regenerate, branching, attachments, image/document input where supported, export, and usage display. Persist message lifecycle and usage metadata. Handle provider timeouts, rate limits, partial streams, cancellation, and retry without duplicate messages. Verify offline chat and RLS; a real Gemini chat needs explicit live approval.

## Phase 09 — Model comparison and routing

**Mandatory stack and exit scope:** Python routing and bounded comparison of eligible Gemini models; Go high-concurrency ingress; no alternate hosted provider.

Allow a user to select 2–4 eligible Gemini models where the user's key supports them and submit one prompt. Run independent parallel requests with bounded concurrency, independent streams, per-model status, latency, token/cost metadata, partial failure handling, and cancellation. Add user preference/rating and optional judge evaluation for accuracy, completeness, clarity, relevance, and instruction following. Explain that model judging is advisory. Enforce workspace budgets and do not start calls to inaccessible models.

## Phase 10 — Agent Studio and runtime

**Mandatory stack and exit scope:** Python custom bounded agent engine and agent SDKs, persisted plans/steps, budgets, approvals, cancellation and workers.

Implement agent CRUD, versioning, instructions, model, tools, knowledge scope, memory settings, permissions, budget, max steps, timeout, retry limit, schedule, and visibility. Implement durable executions with plan/execute/observe/evaluate/complete states, persisted step traces, bounded retries, cancellation, and safe error reporting. The runtime must check permissions before each tool call and enforce limits server-side. Include a deterministic test agent and a Gemini integration path gated by explicit live approval and strict-free policy.

## Phase 11 — Tool registry and approval center

**Mandatory stack and exit scope:** Python policy and approval engine; Rust isolated execution with least privilege, resource/network/filesystem limits and escape tests.

Create typed tool schemas, versioned handlers, categories, authentication references, risk classifications, timeout, permission policies, and audit events. Implement approval requests with action summary, parameters preview, requesting agent, expected effect, risk, expiry, decision actor, and terminal status. Enforce approval in the execution service, not just the UI. Sensitive/destructive/financial/external actions require explicit approval by default. Test rejected, expired, modified, duplicated, replayed, and approved requests.

## Phase 12 — Knowledge and memory

**Mandatory stack and exit scope:** Python ingestion/embeddings and SQL/pgvector scoped retrieval, citations, retention/deletion and durable jobs.

Implement secure upload and ingestion for PDF, DOCX, TXT, Markdown, CSV, XLSX, images, and URLs as appropriate to the approved parser stack. Validate MIME type, extension, size, checksum, ownership, and parser sandbox. Use durable ingestion jobs. Implement text extraction, chunking, embeddings, pgvector, hybrid search, scoped retrieval, citations, collection management, memory policies, and deletion. Apply tenant filtering before vector similarity search. Test cross-workspace retrieval denial and source citation mapping.

## Phase 13 — Multi-agent collaboration

**Mandatory stack and exit scope:** Python/LangGraph and custom orchestration, bounded DAG, independent authorization, budget and recovery tests.

Implement Python/LangGraph team definitions, agent roles, coordinator/planner, task decomposition, dependencies/DAG, bounded parallel execution, scoped shared context, task messages, progress, retries, synthesis, and failure handling. Prevent circular delegation, unbounded recursion, duplicate task creation, and budget bypass. Enforce each agent's own permissions and the caller's maximum privilege. Provide trace visualization. Test a small team scenario and loop prevention.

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

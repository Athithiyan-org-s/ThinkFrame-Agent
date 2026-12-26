# ThinkFrame — Mandatory technology stack

Status: Accepted by owner, 2026-12-06. Binding final target; implementation is staged, not complete. This supersedes earlier technology alternatives and TypeScript-first decisions. See [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md).

[ADR-010](adr/ADR-010-python-first-functional-migration.md) supersedes the zero-TypeScript requirement in ADR-009. Python is the primary application runtime; retain TypeScript and Next.js where needed for existing functionality.

## Required technology by layer

- Web frontend: Next.js App Router, React and TypeScript in `apps/web`. Python-rendered screens are limited to migration compatibility.
- Desktop application: Rust, Tauri, with a practical native or web frontend bridge.
- Apple native applications: Swift, SwiftUI.
- Android native application: Kotlin, Jetpack Compose.
- Primary backend: Python, FastAPI, Pydantic.
- High-concurrency services and API gateway: Go, gRPC, API routing.
- Performance-critical services: Rust, secure execution and sandboxing.
- AI agent runtime: Python, custom agent engine, agent SDKs.
- Multi-agent orchestration: Python, LangGraph, custom orchestration.
- Model training: Python, PyTorch, Transformers.
- Local inference: C++, Python, llama.cpp, PyTorch.
- GPU computing: C++, NVIDIA CUDA.
- Database and memory: SQL, Supabase, PostgreSQL, pgvector.
- Caching and task queues: Python, Go, Redis, durable background workers.
- Infrastructure: Bash, HCL, YAML, Docker, Terraform, GitHub Actions.

Retain Node-based tooling where required by retained clients. Prefer Python for backend development tooling. Existing tests and automatic CI remain, but the owner has excluded manual testing and validation from the migration implementation process. Supporting libraries are not alternative core runtimes. Any substitution of a mandatory technology requires explicit owner approval and an ADR.

## Boundaries

Python owns backend application logic and supports server rendering and browser sessions. Next.js may retain client rendering, browser SDK/session integration and thin compatibility routes when needed. Go owns ingress and high-concurrency routing; public clients use HTTPS and internal services use gRPC. Python owns domain policy, provider adapters, AI intelligence and durable execution; Go must not duplicate business policy. Rust owns isolated execution. PostgreSQL remains authoritative for identity, RLS, audit, durable jobs, usage and results; Redis coordinates cache and dispatch, never sole job or permission authority. Use outbox, idempotency and fencing. Training and GPU inference run separately with data permissions and resource limits.

Phase 06 supports Gemini only, with the user's own API key, encrypted server-side credential references and independently verified strict-free eligibility. No 200+ model requirement, other hosted providers, aggregators or arbitrary endpoints in active scope. Preserve disabled legacy adapters and evidence. Initial live acceptance is limited to one eligible Gemini text model with a separately approved user-owned key. Additional eligible models do not become callable until individually validated and authorized.

## Delivery

All listed target technologies are required in their assigned [roadmap phases](../ROADMAP.md), not necessarily the MVP. Preserve legacy functionality and rollback paths. Do not require a zero-TypeScript count. Report implementation separately from verification; no manual acceptance checks are run during migration. Keep external Phase 04/05 acceptance and release gates. No live credentials, paid usage, hosted changes, merge or deployment is authorized by this decision alone.

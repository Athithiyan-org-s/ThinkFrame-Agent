# ADR-008: Mandatory ThinkFrame polyglot architecture

Status: Accepted by owner. Date: 2026-12-06.

## Context

ThinkFrame has a TypeScript web foundation and an incremental Python migration. The owner requires the exact proposed final stack, not an optional selection of languages. Preserve all existing phase history, implementation and security gates.

## Decision

The [mandatory technology stack](../TECH_STACK_FINAL.md) is binding: Next.js/React/TypeScript/JavaScript web; Tauri/TypeScript/Rust desktop; Swift/SwiftUI Apple; Kotlin/Jetpack Compose Android; Python/FastAPI/Pydantic core and custom agent engine with agent SDKs; Python/LangGraph multi-agent orchestration; Go/gRPC ingress; Rust isolated execution; PyTorch/Transformers training; C++/Python/llama.cpp/PyTorch inference and C++/CUDA GPU; Supabase/PostgreSQL/SQL/pgvector; Python/Go/Redis workers and cache; Bash/HCL/YAML/Docker/Terraform/GitHub Actions.

Gemini is the sole active Phase 06 cloud provider, using authenticated user-owned keys with encrypted server-side storage. The 200+ model target and other cloud providers are superseded. Preserve compatible historical code and test evidence with non-Gemini paths disabled. Keep independently verified strict-free policy and no paid fallback. Initial live acceptance is limited to one eligible Gemini text model with a separately approved user-owned key. Additional eligible models do not become callable until individually validated and authorized.

## Alternatives considered

- TypeScript-first domain runtime: fewer languages but conflicts with the Python-first decision.
- Optional polyglot expansion: lower immediate complexity but fails the binding final target.
- Big-bang rewrite: risks data loss, regressions and unverified security.

Choose staged migration to the exact stack. A technology substitution or cloud scope expansion requires explicit owner approval.

## Consequences and verification

Maintain one domain-policy authority and one durable job ledger, versioned HTTP/gRPC contracts, and isolated Rust and GPU execution boundaries. Redis coordinates dispatch and cache; PostgreSQL owns durable jobs. Go and Redis add operational complexity; native clients and GPU workloads require specialized tests. Deliver all required components in their roadmap phases, preserving existing routes until exact-head parity, migration rehearsal, rollback and security evidence exists.

This ADR supersedes conflicting choices in ADRs 001–007, prior prompts and provider proposals. It does not establish phase completion, waive Phase 04/05 external acceptance, authorize live credentials or charges, or approve merging/deployment.

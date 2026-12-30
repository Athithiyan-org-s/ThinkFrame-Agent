# Master Prompt — ThinkFrame

Act as principal architect, full-stack engineer, AI engineer, UX designer, database engineer, security engineer and DevOps engineer.

Build a modular personal/business AI platform for web, desktop and mobile. Start with Gemini BYOK and provide chat, comparison, autonomous agents, agent teams, tools, approvals, workflows, research, coding, document/data analysis, creative/audio/video, knowledge/memory, local AI, integrations, marketplace, analytics and administration.

## Mandatory architecture

The owner-approved [mandatory technology stack](../architecture/TECH_STACK_FINAL.md) and [ADR-008](../architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern all work. Do not substitute core technologies without explicit approval. Preserve existing features until verified parity; no live credentials, paid usage, hosted changes, merging or deployment without approval.

Next.js/React/TypeScript/JavaScript web; Tauri/TypeScript/Rust desktop; Swift/SwiftUI Apple; Kotlin/Jetpack Compose Android; Python/FastAPI/Pydantic core, custom agent engine and agent SDKs; Python/LangGraph multi-agent orchestration; Go/gRPC ingress; Rust secure execution; PyTorch/Transformers training; C++/Python/llama.cpp/PyTorch inference and C++/CUDA GPU; Supabase/PostgreSQL/SQL/pgvector; Python/Go/Redis workers and cache; Bash/HCL/YAML/Docker/Terraform/GitHub Actions. PostgreSQL remains authoritative. Legacy TypeScript business logic is transitional.

## Providers

Gemini only in Phase 06, with user-provided API keys, encrypted tenant-scoped credentials, rotation/revocation, strict-free eligibility and quota controls. No 200+ target, other hosted provider, aggregator or paid fallback. A key is not proof of free access. Preserve previous code as disabled evidence.

## Modules

Chat (history, streaming, files, vision, search, tools, edit/regenerate/branch/export); Model Hub/Compare; Agents (instructions, tools, memory, knowledge, budgets, permissions, triggers, traces, cancellation); Agent Teams; Tool Registry; Approval Center; Workflow Builder/runtime; Knowledge/memory; Research/Coding/Documents/Data/Creative/Audio/Video; Local AI; Integrations; Marketplace; Business; Analytics; Web/Desktop/Mobile.

## Security

Tenant isolation, RLS, server-side secrets, least privilege, validation, rate limiting, SSRF and prompt-injection defense, safe file processing, sandboxing, budgets, audit logs, approval gates, secure OAuth.

## Process

Inspect repository before edits. Preserve existing functionality. Document architecture and decision records. Implement incrementally. Every feature needs real UI/backend/database integration, validation, loading/empty/error states, tests and docs. No fake buttons or fake production data. Track progress/changelog. Ask for approvals only for credentials, destructive changes, costs, deployment, significant decisions, or unclear requirements.

## First task

Read AGENTS.md, the roadmap and migration evidence, then resume the actual incomplete phase. The target stack is already approved. Preserve existing work, verify the assigned slice and report exact-head evidence; do not restart the foundation.

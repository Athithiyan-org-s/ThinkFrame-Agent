# System Architecture

The [mandatory technology stack](TECH_STACK_FINAL.md), [system design](SYSTEM_DESIGN.md) and [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md) govern the final architecture.

## High-level

The [autonomous intelligence engine](AUTONOMOUS_INTELLIGENCE.md) is the core objective execution target under [ADR-009](adr/ADR-009-autonomous-adaptive-intelligence.md): one execution agent for simple work; dynamically delegated, bounded multi-agent collaboration for complex work. Plan revisions, evidence, shared budgets and terminal outcomes are durable. See the [follow-up register](../AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md). This extends ADR-004 and ADR-008 without changing their trust boundaries.

Clients (Web/Desktop/Mobile) use application services and Supabase. Supabase provides PostgreSQL, Auth, Storage, Realtime, RLS, and pgvector. An AI gateway normalizes provider APIs and routes requests. Separate orchestrator/worker services handle durable agent runs, workflows, ingestion, scheduled tasks, and long-running media tasks.

```mermaid
flowchart TD
 Clients[Web / Desktop / Mobile] --> App[Application UI and API]
 App --> Ingress[Go ingress / gRPC]
 Ingress --> Core[Python FastAPI core]
 Core --> Supabase[Supabase Auth, PostgreSQL, Storage, Realtime, RLS]
 Core --> Gateway[Python AI Gateway]
 Core --> Orchestrator[Python / LangGraph Orchestrator]
 Gateway --> Cloud[Gemini BYOK]
 Gateway --> Local[Local AI Gateway]
 Orchestrator --> Tools[Tool Registry and Approval Policy]
 Orchestrator --> Workers[Python / Go workers]
 Workers --> Cache[Redis]
 Tools --> Rust[Rust sandbox]
 Supabase --> Vector[pgvector Knowledge Retrieval]
 Workers --> Supabase
```

## Modules

Identity/workspaces; provider connections/model registry; chat; comparison/routing; agent runtime; tools/approvals; agent teams; workflow builder/runtime; knowledge/memory; research/coding/doc/data/creative/audio/video; local AI; integrations/marketplace; analytics/budgets/billing; governance/admin.

## Rules

- Provider-specific code lives behind adapters.
- Capabilities are model-specific and truthful; unsupported features are not faked.
- Secrets remain server-side.
- Tenant access is enforced by application authorization and RLS.
- Agents are bounded, observable, cancellable, budgeted, and permission-scoped.
- Workflow execution is durable server-side; visual editor is not runtime.
- Long-running tasks use workers rather than fragile request timeouts.
- External side effects use approval policies and idempotency where possible.
- Local inference uses a user-configured gateway, separate from Supabase.

## MVP

Responsive web, authentication/workspaces, Gemini-only user-key integration, model registry, chat/streaming, model comparison, basic agents, limited approved tools, and usage tracking.

Architecture and technology choices must be reviewed before foundation implementation.

# Architecture Overview

Goals: secure multi-tenant AI workspace, provider portability, extensibility, bounded observable execution, cost controls, accessibility and resilience.
Logical path: clients → Next BFF where needed → Go ingress → Python core → governed Gemini/local adapters, durable workers, Redis coordination and Supabase. Long work persists state and supports cancel/retry/timeout/recovery.
Phase 01 owner-approved 2026-11-28; see stack, system design and ADRs. Phase 02 implements web, TypeScript, pnpm/Turbo, Tailwind, contracts and Supabase clients.
Bounded contexts: identity/workspaces, providers/models, chat, agents, tools/approvals, knowledge, automation, integrations, billing.
Adapters declare auth, discovery, capabilities, streaming/tools/structured outputs/modalities, usage and error/retry semantics; capability-check before route.
Agent: authenticate, load version/policy, scope context, persist run, budget plan, authorize tool, approve, execute, trace, enforce limits, persist result.
Prompts, documents, model output, external responses are untrusted. Server enforces permissions. Track correlation, workspace, actor, execution, provider/model, usage, latency and terminal state; redact sensitive values.

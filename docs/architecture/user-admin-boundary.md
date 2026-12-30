# User application and admin control plane boundary

Status: Accepted by project owner, 2026-12-29. Implementation pending.
Scope: Web, desktop, Android, iOS, admin, shared backend. Applies to all future implementation units, phases and batches.

## Decision
Keep the user experience focused on AI productivity and centralize shared platform operations in the existing admin application. Do not duplicate business logic. Paid providers are optional, not prohibited or mandatory; free/local remains the default.

## Ownership
| Capability | User application | Admin control plane |
|---|---|---|
| Chat, history, temporary chat, search, projects, library, artifacts, uploads, images, voice | Own experience | Platform policies only |
| Models and reasoning | Select authorized models and reasoning options | Shared catalog, downloads, deletion, GGUF, Hugging Face, MergeKit, load/unload, CUDA, context and resource limits |
| Providers | Personal BYOK, free/paid opt-in, personal model choice and usage | Approved providers, shared credentials, global routing, budgets and availability |
| Training | Authorized requests and own results | Shared training/fine-tuning execution, scheduling and resource controls |
| Agents, workflows, objectives | Create, execute, monitor and cancel own authorized work | Authorized platform monitoring, restrictions and workload cancellation |
| Knowledge, memory, tools and apps | Manage own data and connections | Retention, tool approval, sandbox policies and platform restrictions |
| Workspaces | Authorized workspace membership and settings | Platform-wide workspace management |
| Account | Profile, appearance, privacy, personal security | User suspension, global RBAC, security policies and audit |
| Infrastructure | User-owned device controls where appropriate | Shared GPU/CPU/RAM/VRAM, servers, Redis, PostgreSQL, workers, diagnostics, maintenance and workload draining |
| Feature configuration | Consume authorized capabilities | Versioned cross-client feature flags and policies |

## Provider policy
Support local, free cloud, optional paid cloud and hybrid routing. Paid usage is disabled by default and requires explicit authorization, encrypted credentials, scoped access, configurable budgets/token limits and usage/cost receipts. Never silently fall back to a paid provider. Enforce limits server-side and fail closed when authorization or budget cannot be established. Preserve existing strict-free defaults; replace blanket paid-provider prohibitions only where needed to support explicit opt-in.

## Implementation
- Review existing web routes /app/models, /app/local-ai, /app/training, /app/ai-settings, /app/account-settings and /app/workspaces, and equivalent native screens. Keep user-scoped functions; relocate shared operational controls to apps/admin.
- Extend existing admin sections rather than create parallel control planes. Keep shared API/service implementations and scoped contracts.
- Enforce backend RBAC, workspace ownership, AAL2 for privileged operations, audit redaction and tenant isolation. Hiding UI controls is not authorization.
- Preserve user-owned device controls, existing data, routes where compatible, and working functionality. Use safe redirects or permission-aware views for relocated routes.
- Propagate global feature and provider policies consistently across all clients.
- Verify ordinary users cannot invoke admin operations directly; verify authorized admin actions affect real resources, personal BYOK isolation, free-only defaults, paid consent and budget enforcement, and cross-client behavior.
- Continue actual outstanding AAI-01–09, Phases 04–21 and Batches 01–25 implementation. This decision is not evidence that any feature is already complete.

## Trade-offs
A separate control plane reduces user clutter and privilege exposure but requires consistent authorization and shared contracts. User and admin views may coexist when scopes differ. Do not remove legitimate user functionality merely because an admin equivalent exists.

## Delivery constraints
Use existing PR #90 on feat/thinkframe-autonomous-integration. No merge, force-push, new PR, production changes or mandatory paid services. Preserve existing architecture and user data. Implement incrementally and verify affected behavior. Future implementation agents must consult this decision before changing navigation, permissions, model/provider controls or administrative functionality.

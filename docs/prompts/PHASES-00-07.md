# Sequential implementation prompts — Phases 00–07

Run one phase at a time. Follow AGENTS.md and the prompt-stage checklist. The owner-approved [mandatory technology stack](../architecture/TECH_STACK_FINAL.md) and [ADR-008](../architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern all work. Do not substitute core technologies without explicit approval. Preserve existing features until verified parity; no live credentials, paid usage, hosted changes, merging or deployment without approval.

## Phase 00 — Repository audit and product discovery

**Mandatory stack and exit scope:** Inventory actual Git branches, implementation, dependencies, security and test evidence; retain history.

Inspect the repository and Git history without modifying user work. Record current branch, default branch, status, tracked files, workflows, existing conventions, dependencies, environment files, tests, and deployment configuration. Inspect the current runner workflow and preserve it.

Create:

- docs/audit/repository-inventory.md
- docs/audit/product-requirements.md
- docs/audit/mvp-backlog.md
- docs/audit/risks.md

Define users, jobs-to-be-done, top journeys, MVP exclusions, quality attributes, acceptance criteria, and unresolved decisions. Identify secrets or risky configuration without printing secret values. Exit only when the audit is complete.

## Phase 01 — Technology and architecture decisions

**Mandatory stack and exit scope:** Adopt the mandatory stack and ADR-008, document interfaces and trust boundaries; no substitute technologies.

Record the already-approved stack, ADR-008, data and trust boundaries, API and deployment topology, and staged migration. Compare implementation approaches within the selected technologies, not substitute stacks. Do not reopen the decision.

## Phase 02 — Project foundation

**Mandatory stack and exit scope:** Next.js/React/TypeScript/JavaScript, Python/FastAPI/Pydantic, shared contracts, pinned tooling, Docker and GitHub Actions.

After stack approval, scaffold only the selected architecture. Add package scripts, strict typing, formatter, linter, test runner, environment validation, structured logging, central error handling, health checks, typed configuration, CI validation, and developer setup documentation.

Create safe .env.example. Add no secrets. Preserve the existing runner workflow; adjust it only if necessary and explain the change. Provide reproducible local commands. Verify install, lint, typecheck, tests, and build.

## Phase 03 — Supabase foundation

**Mandatory stack and exit scope:** Supabase/PostgreSQL/SQL, Auth, RLS, Storage, migrations, generated types and pgvector ownership; test tenant isolation.

Configure local and remote environment strategy, migrations, generated database types, auth integration foundations, storage buckets, RLS, and seed data limited to non-sensitive development fixtures. Create initial identity/tenancy tables from docs/architecture/data-model.md.

For every exposed table:

- Enable RLS.
- Write explicit policies for each supported operation.
- Validate membership and role.
- Test owner/member/viewer boundaries.
- Test cross-workspace denial.
- Review joins, RPCs, views, and storage access.

Do not apply destructive production migrations. Document Supabase setup and migration commands.

## Phase 04 — Authentication and workspaces

**Mandatory stack and exit scope:** Python domain services, Supabase identity/RLS, Next.js session BFF; migrate legacy logic with contract and rollback parity.

Implement signup, login, logout, email verification, password recovery, session refresh, protected routes, user profile, avatar upload, personal workspace, organization creation, invitations, member listing, role assignment, and workspace switching.

Backend must derive caller identity from a verified session. Never trust client-supplied user/workspace IDs alone. Test unauthorized, expired, and cross-tenant paths. Include clear loading, error, and success states.

## Phase 05 — Application shell and design system

**Mandatory stack and exit scope:** Next.js/React/TypeScript accessible UI, authenticated Python dashboard reads, real metrics and responsive/browser acceptance.

Implement responsive app layout, sidebar, top bar, workspace selector, user menu, theme switching, command palette, notifications foundation, breadcrumbs, navigation guards, reusable components, design tokens, keyboard/focus states, and accessible labels.

Build the authenticated dashboard with real quick actions, activity, favorites, approvals and usage. Build only real navigable pages/placeholders that are explicitly labeled as not yet implemented. Do not show working-looking controls that are inert. Test desktop, tablet, and mobile breakpoints.

## Phase 06 — Provider gateway

**Mandatory stack and exit scope:** Python Gemini-only BYOK, encrypted user-owned keys, strict-free eligibility, quota, discovery, streaming, health and usage; Go/gRPC ingress contract and implementation after Python parity. No 200+ model target or other hosted providers.

Implement the Python Gemini-only provider gateway with authenticated user-provided API keys. Mask key input; validate connection server-side, bind encrypted Supabase Vault references to the caller/workspace, rotate and revoke, and return only redacted status. No global credential fallback, arbitrary provider URL, other hosted provider, aggregator or 200+ model requirement. Keep earlier implementations as disabled references.

Implement Gemini discovery, normalized generation and streaming, cancellation, timeout, health, error mapping, bounded retry, usage settlement and atomic account/model/user/workspace quotas. Verify free eligibility independently of key possession, fail closed on unknown/paid/trial/exhausted routes, and never silently fall back. Test isolation, key revocation, quotas, transport and cancellation with disposable fixtures. Live inference needs explicit approval; mocks do not prove access. Initial live acceptance is limited to one eligible Gemini text model; additional eligible models require their own validation and authorization.

## Phase 07 — Model registry and Model Hub

**Mandatory stack and exit scope:** Python Gemini registry and TypeScript UI; only validated models available to the user's own connection; truthful capabilities.

Build database-backed provider/model records and a model catalog UI. Implement discovery where the provider supports it; otherwise mark discovery unavailable; accept only validated Gemini model IDs from the user's connection. Store provider model IDs, capabilities, context limits, modalities, status, pricing snapshots, source, and updated_at.

Add search, filters, favorites, recently used, details, provider status, and access state. Make unsupported capabilities visible. Do not claim a model is callable unless the connection is valid and the model is accessible. Test stale catalog handling and permission boundaries.

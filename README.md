# ThinkFrame

**Think beyond boundaries.**

Unified Python-first polyglot workspace for AI, agents, workflows, knowledge and tools.

[Product identity and logo](docs/product/THINKFRAME_BRAND.md). The existing
`AI-Agent` repository and technical identifiers are retained for compatibility.

## Vision

ThinkFrame's defining intelligence is **autonomous adaptive multi-agent execution**: one execution agent for simple objectives and dynamically selected specialist teams for complex work, with bounded self-planning, adaptation and verification. See the [core intelligence architecture](docs/architecture/AUTONOMOUS_INTELLIGENCE.md), [ADR-009](docs/architecture/adr/ADR-009-autonomous-adaptive-intelligence.md) and [implementation follow-ups](docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md). The integration draft implements adaptive local objectives. [Current phase coverage and open work](docs/ROADMAP.md) distinguish source delivery from release acceptance.

A modular AI workspace starting with Gemini BYOK and supporting chat, model comparison, autonomous agents, agent teams, workflows, research, coding, creative tools, knowledge and memory, integrations, and local AI.

## Status

The Python-first polyglot candidate and adaptive local runtime are integrated in [draft PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90). See the [integration record](docs/migration/INTEGRATION_IMPLEMENTATION.md) for commits, dependencies and migration history. Production acceptance remains pending.

## Principles

- Provider/model agnostic: use adapters and capability metadata, not provider-specific assumptions.
- Modular: features can be independently developed, tested, and extended.
- Approval-controlled autonomy: sensitive or high-impact actions require human approval.
- Privacy and tenant isolation: user, workspace, and organization data must be protected.
- Honest capability reporting: unavailable models, integrations, or features must be clearly identified.
- Incremental delivery: each phase must be implemented, tested, and verified before being marked complete.

## Start Here

- [Architecture](docs/architecture/overview.md)
- [Mandatory Technology Stack](docs/architecture/TECH_STACK_FINAL.md)
- [Roadmap](docs/ROADMAP.md)
- [Database Plan](docs/architecture/database-plan.md)
- [Security](docs/security.md)
- [Provider Strategy](docs/ai/provider-strategy.md)
- [Prompt Library](docs/prompts/README.md)

## Backend

Supabase is the primary platform for PostgreSQL, Auth, Storage, Realtime, RLS, and pgvector. Long-running agent and workflow execution should use dedicated worker/runtime services where appropriate.

## Current State

The final stack is owner-approved. PR #49 tracks Python migration; PR #81 reconciles branding and binding stack documentation.
**Status:** Phase 03 hosted database foundation is complete. Phase 04 authentication and workspace management is **partially complete**: implementation, hosted database hardening, automated application checks, and database CI have passed. Live hosted Auth/SMTP and Resend email acceptance remain outstanding. The Vercel deployment step is intentionally deferred for a later deployment pass. Phase 05 production-readiness work is **in progress**; authenticated responsive viewport and automated accessibility/contrast verification, plus a passing acceptance CI run on the latest remediation, remain outstanding. The platform is not production-ready.

## Roadmap

The complete phased plan, statuses, exit criteria, acceptance gates and architecture direction are maintained in **[docs/ROADMAP.md](docs/ROADMAP.md)**.

Upcoming milestone: Phase 06 — Gemini-only provider gateway with user-provided keys, Python policy, streaming, quota and secure credential lifecycle. Phase 10 is the agent runtime.

## Stack

Mandatory final target: [TECH_STACK_FINAL.md](docs/architecture/TECH_STACK_FINAL.md) and [ADR-008](docs/architecture/adr/ADR-008-mandatory-polyglot-stack.md). Next.js/React/TypeScript web, Python/FastAPI core, Go/gRPC ingress, Rust sandbox, Python/LangGraph orchestration, PyTorch/Transformers/llama.cpp/C++/CUDA, Supabase/PostgreSQL/pgvector, Python/Go/Redis workers, Tauri/SwiftUI/Jetpack Compose clients and Docker/Terraform/GitHub Actions. Delivery is staged, not a claim of current implementation.

## Hosted Supabase foundation

Connected project `imcxwffahbtprubnpzur` (Seoul, PostgreSQL 17.12) is ACTIVE_HEALTHY. Hosted migrations 001–014 are recorded. All six public application tables have row-level security enabled and forced. Read-only verification confirmed the hardened invitation/organization RPC boundary: public wrappers are SECURITY INVOKER, privileged implementations are in the non-REST-exposed private schema, function search paths are empty, anonymous execute is denied, and authenticated execute is granted only to the intended functions.

The hosted security and health advisors currently report zero findings. Three informational unused-index notices remain; no indexes were removed based only on sparse usage statistics. Hosted synthetic invitation expiry/acceptance checks were transaction-scoped and rolled back. The hosted application tables were empty at the latest read-only verification.

See [Phase 03 hosted report](docs/PHASE03_HOSTED_IMPLEMENTATION.md) and [Phase 04 hosted implementation report](docs/PHASE04_HOSTED_IMPLEMENTATION.md).

## Phase 04 application foundation

The web app includes signup/sign-in, email-verification callback and resend, password recovery/reset, profile/avatar routes, personal and organization workspaces, membership roles, workspace settings, audit history, and invitation creation/list/revoke/resend/accept/reject.

Invitation tokens are stored as digests, resend rotates tokens, expiry is persisted, the database enforces a resend cooldown, and production invitation creation fails closed when HTTPS app origin or Resend delivery configuration is missing.

Application CI passed on code snapshot `6f28473`: formatting, lint, TypeScript, 38 unit tests, production build, Chromium installation, and 5 Playwright browser smoke tests. Database CI passed on the same snapshot: migration replay, database lint, pgTAP security tests, generated TypeScript types, and application/generated-type checking. See the Phase 04 report for run links and scope.

## Deferred live acceptance

Real hosted signup confirmation, Auth SMTP delivery, password-recovery email, Resend invitation delivery, and live account-to-account invitation journeys have not been run. They require a deployed HTTPS app, hosted Supabase Auth configuration, separate Auth SMTP and Resend sender configuration, and controlled test inboxes.

Vercel deployment is deferred by the owner and will be revisited during the final hosting/deployment stage. No Vercel project or application deployment was created. The owner explicitly approved a sequencing exception: Phase 05 shell development proceeds while Phase 04 external acceptance remains outstanding. Phase 04 stays partially complete; Phase 05 is tracked independently and remains partially complete. On remediation commit `5cdbe84`, formatting, lint, type-check, 61 unit tests, production build, and 6 Playwright smoke tests passed; database CI passed. Authenticated responsive viewport and automated accessibility/contrast verification remain outstanding. See [Phase 05 implementation report](docs/PHASE05_IMPLEMENTATION.md).

## Development

Local CLI/Docker is optional. GitHub Actions validates application and database changes using disposable CI services. CI does not deploy the web app or configure hosted Auth/email settings.

Phase 05 CI first validated the disposable Supabase/test-user setup, then stopped on a Prettier parse error in the accessibility test before executing tests. Fixed in `f1f4b0a80bcd405d18732371861d6005e6eb3f91`; acceptance CI is pending.

CI security refinement: local Supabase startup output is suppressed to avoid printing generated service keys, and the ephemeral anon/service keys and generated E2E password are masked in GitHub Actions logs. No secrets are committed.

## Authenticated E2E remediation update

The first full CI browser execution exposed a real public-environment bundling defect: the client helper passed the complete `process.env` object to validation, preventing Next.js from statically replacing `NEXT_PUBLIC_*` variables in the client bundle. The authenticated browser therefore displayed a missing Supabase configuration alert and all login-dependent scenarios failed before authentication. Fixed in `env.ts` by referencing each public variable directly, with a regression unit test. Re-run CI on the fix commit is required before acceptance. Responsive and axe tests did not reach their intended authenticated states in the failed run; no responsive/accessibility pass is claimed.

## Python-first architecture transition

Python/FastAPI is the target backend and agent runtime; the existing
Next.js/TypeScript application remains active. An opt-in private core API
starts the incremental migration without replacing Supabase or changing
hosted data. See the [core API](apps/core-api/README.md) and
[architecture migration](docs/architecture/PYTHON_FIRST_MIGRATION.md).
Existing phase acceptance and deployment restrictions remain in force.

For the isolated Python migration, see the [repository audit and phase matrix](docs/migration/REPOSITORY_AUDIT.md),
[private API setup and rollback controls](apps/core-api/README.md), and
[service boundaries decision](docs/architecture/adr/ADR-007-python-core-boundaries.md).

## Local startup

From the repository root, activate the Python environment containing
`apps/core-api/requirements-web.txt`, install the pinned frontend dependencies
with `pnpm install --frozen-lockfile`, and start local Supabase. Export its API
URL and anon/publishable key in the parent shell as `SUPABASE_URL` and
`SUPABASE_PUBLIC_KEY`. The launcher also accepts their existing
`NEXT_PUBLIC_SUPABASE_*` aliases.

```bash
pnpm dev
```

Open the **Official ThinkFrame Next.js frontend** address printed by the
launcher (port 3000). The sidebar dashboard and all browser pages are in
`apps/web`. FastAPI listens on loopback port 8000 for the Next.js server.
Port 8010 can already be occupied. Only explicitly selected backend services
or workers are started alongside this pair.

`pnpm dev` enables local workspace writes and manual invitations. To also
manage a Gemini connection, supply the existing dedicated
`AI_GEMINI_BYOK_DSN` and `AI_GEMINI_MODEL_ID` to the parent shell and run:

```bash
python scripts/start_thinkframe.py --client next --enable-workspace-writes --enable-invitations --gemini-connection
```

The BYOK writer DSN reaches only the private core. Credential management and
inference have separate gates. Keep local dotenv files out of `apps/web`.
Use `--semantic`, `--local-model`, `--local-durable`, `--workflows`,
`--workflow-schedules`, `--approvals` and `--maintenance` only with their
existing prerequisites. Private media requires the workflow profile and the
explicit `THINKFRAME_MEDIA_STORAGE_ENABLED=true` setting.

For the temporary Python UI, select `--client python` or `pnpm dev:python`.
It uses its own sessions and port 8010. Local Compose also starts Next.js by default. To select the Python client
use `docker compose -f compose.yaml -f compose.python-compat.yaml up web`. Existing hosted TLS and
landing-only profiles retain their separate compatibility entry points.
`pnpm dev:legacy` selects the historical backend rollback before startup.

See the [development setup](docs/DEVELOPMENT_SETUP.md), [browser and backend
operation inventory](docs/architecture/CLIENT_ARCHITECTURE.md), and
[Python service guide](apps/core-api/README.md). Development continues in
[PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90).

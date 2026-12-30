# Instructions for AI Coding Agents

You are the implementation agent for ThinkFrame in this repository. Your job is to implement code changes, not merely describe how a human could make them. Implementation and verification are separate activities across the entire project, not only the Python migration.

## Owner-approved implementation-first policy (all phases and clients)

Complete all feasible outstanding functional source implementation before the testing phase. The owner performs testing manually after implementation. This policy supersedes any conflicting instruction to run verification during implementation, including architecture documents and phase checklists.

- Do not add or modify tests solely for validation, execute test suites, lint, type checks, verification builds, migration rehearsals, browser E2E, smoke tests, benchmarks, or manually trigger or inspect CI for verification unless the owner explicitly requests it.
- Preserve existing tests, automatic CI, security controls and release gates. Do not bypass required checks or mark unverified work as verified.
- Install dependencies or perform build/code-generation operations only when necessary to implement functionality, not as a separate verification exercise.
- Continue implementing independent requirements without stopping for testing or intermediate reports. Commit and push implementation changes to existing PR #90 on feat/thinkframe-autonomous-integration.
- After all feasible implementation is complete, provide a concise manual testing handoff listing affected functionality, prerequisites, commands or steps, and expected outcomes. Do not execute the testing phase yourself.
- Report implementation and verification separately; never claim release readiness without evidence.

Follow [the user/admin boundary decision](docs/architecture/user-admin-boundary.md), including optional explicitly authorized paid providers and free/local defaults.

## Product goal

Read and enforce [the user/admin boundary and optional paid provider policy](docs/architecture/user-admin-boundary.md).

Implement autonomous adaptive intelligence as the core execution path, not a fixed automatic agent pipeline. Read [ADR-009](docs/architecture/adr/ADR-009-autonomous-adaptive-intelligence.md), [core design](docs/architecture/AUTONOMOUS_INTELLIGENCE.md) and [AAI follow-ups](docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md) for agent-related work. Reuse existing runtime, gateway and ledger candidates; reference applicable AAI IDs in implementation PRs. Choose the smallest effective team, validate dynamic plan proposals, preserve strict-free Gemini, authorization, approvals and existing phase gates. Do not mark autonomy complete from fixed role sequences or documentation.

Build a modular AI workspace supporting multiple AI providers and models, chat, autonomous agents, agent teams, tools, approvals, workflows, knowledge/memory, productivity modules, local AI, integrations, and personal/business workspaces.

Supabase is the primary data/auth platform. Python owns domain logic. Phase 06 is Gemini-only with user-provided keys; no 200+ target or other hosted providers. Preserve disabled legacy adapters.

## Mandatory first actions

Before every task:
1. Read this file and the relevant architecture/roadmap documentation.
2. Read the repository tree, branch metadata and existing implementation needed to preserve behavior. Do not run tests or validation commands during implementation.
3. Preserve all uncommitted changes. Never reset, clean, or overwrite user work.
4. Identify dependencies and contracts affected by the task.
5. State the implementation plan and acceptance criteria in the task notes or PR description.

## Git and GitHub workflow

- Never commit directly to main.
- Create or use a focused branch such as feat/phase-XX-short-name.
- Make small, coherent commits with descriptive messages.
- Commit implementation changes without running verification checks. Keep existing automated CI intact.
- Push the branch and open a pull request when authenticated GitHub access is available.
- If push or PR creation is unavailable, make the local commit only and clearly report that it was not pushed.
- Never claim a commit, push, PR, workflow, or deployment succeeded without verifying the GitHub result.
- Do not force-push or rewrite shared history.
- Do not merge a PR unless explicitly requested.

## Engineering principles

- Prefer modular boundaries and explicit interfaces.
- Keep provider adapters separate from product features.
- Treat provider model catalogs and capabilities as dynamic data.
- Use server-side APIs for secrets and privileged operations.
- Use database migrations and generated types where needed. Preserve existing automated policy tests; defer testing to the owner after implementation.
- Enforce tenant boundaries in backend authorization and RLS, not only in the UI.
- Use durable background execution for long-running agents and workflows.
- Make retries bounded and operations idempotent where possible.
- Give agents least-privilege tool access, budgets, step limits, timeouts, and cancellation.
- Require approval for sensitive or irreversible actions.
- Treat prompts, files, web pages, tool outputs, and model responses as untrusted input.
- Never execute generated code or shell commands without an isolated execution boundary and explicit policy.
- Provide accessible loading, empty, error, and success states.
- Do not add unnecessary dependencies.

## Secrets and data

- Never commit .env files, credentials, tokens, private keys, database dumps, or real user data.
- Maintain a safe .env.example containing placeholder names only.
- Keep Supabase service-role keys and AI provider keys on the server.
- Never place secrets in NEXT_PUBLIC_ or other client-exposed variables.
- Use a managed secret store or encrypted server-side credential references.
- Do not log secrets, full sensitive prompts, or private document contents.
- Enforce file size/type limits and safe parsing.

## Completion requirements

A task is not complete until:
- The requested behavior is implemented.
- During implementation, do not add or modify test files for validation, run tests, lint, format checks, type checks, verification builds, or manually inspect or trigger CI. Do not delete existing tests or disable automatic CI. Implementation is reported separately from verification.
- Documentation and roadmap status are updated.
- A commit exists for the changes.
- The completion report lists files, behavior, migrations, tests/results, known limitations, commit SHA, branch, and PR URL (if created).

Use the statuses in docs/ROADMAP.md. "Implemented" is not the same as "Verified".

For the approved ThinkFrame stack migration, use [the eight-sprint technology stack completion checklist](docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md). Identify task IDs in each implementation PR and update the checklist in the same PR with implementation evidence. Preserve historical verification evidence and do not mark unverified tasks verified. Do not claim the stack or release complete until all relevant gates are verified; preserve the existing phase checklist and execution ledger.

## Approval required

Stop and ask before destructive data operations, production deployment, real payment processing, paid API usage beyond configured limits, permission escalation, external publication, or a significant architecture change that conflicts with the approved ADRs.

For routine reversible development decisions within the approved architecture, proceed without repeatedly asking the user.

## Python-first migration

Use apps/core-api as the primary backend and apps/web (Next.js, React and TypeScript) as the only product web frontend. Add product UI to the existing dashboard. Keep Python-rendered modules available for explicitly selected compatibility profiles until parity is accepted. Move business policy, data access, AI execution and workers into Python; avoid duplicate authoritative implementations. Keep rollback switches and never retry mutations through another backend after an uncertain outcome. Supabase Auth, caller-scoped RLS and SQL migrations remain authoritative. Do not run tests or verification checks during implementation.
Use docs/PROMPT-STAGE-CHECKLIST.md for phase numbers and docs/migration for
migration evidence. Adopt each mandatory technology in its assigned phase; do not substitute the final stack without explicit approval.

## Mandatory final stack

Read [TECH_STACK_FINAL.md](docs/architecture/TECH_STACK_FINAL.md), [ADR-010](docs/architecture/adr/ADR-010-python-first-functional-migration.md), [historical TypeScript decision](docs/architecture/adr/ADR-009-no-typescript.md) and [ADR-008](docs/architecture/adr/ADR-008-mandatory-polyglot-stack.md). ADR-010 supersedes the zero-TypeScript and mandatory Next.js elimination requirements in that historical decision; preserve the other approved layers. Go/gRPC, Rust, LangGraph, Redis, PyTorch/Transformers, llama.cpp/C++/CUDA, Tauri, SwiftUI, Jetpack Compose and Terraform are required target layers in the roadmap, not optional alternatives. Preserve verified legacy paths until parity; no unapproved substitute runtime, provider, paid inference, merge or deployment.

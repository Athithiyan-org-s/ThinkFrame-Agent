# Phase 00 Repository Inventory

**Audit date:** 2026-11-28  
**Scope:** GitHub remote inspection through authenticated repository tools. A local checkout, filesystem tree command, and local `git status` were not available; therefore local working-tree cleanliness and installed/runtime state are **not verified**.

## Repository and Git facts

- Repository: `Athithiyan-org-s/AI-Agent`
- Default branch: `main`
- Audit branch: `feat/ai-platform-foundation` (exists)
- PR #1: open, draft, base `main`, head `feat/ai-platform-foundation`; not merged.
- PR head observed: `a46774c67a04b068ad6caba3c34ea41c6923c0ec`
- PR base observed: `155b243a5d7ce7fbe8d835f29a1688970c63069c`
- PR describes one foundation commit and 12 changed files; no application implementation is claimed.
- No force push, merge, or main-branch write is part of this audit.

## Files directly inspected

- `AGENTS.md`
- `README.md`
- `docs/architecture/overview.md`
- `docs/architecture/data-model.md`
- `docs/ROADMAP.md`
- `docs/security/threat-model.md`
- `docs/prompts/MASTER.md`
- `.github/workflows/test-both-runners.yml`

The expected `docs/PROGRESS.md` was absent on the inspected foundation branch and is created in this audit.

## Repository structure (verified paths; not a complete tree listing)

- Root: README, AGENTS, safe environment template, PR template.
- `docs/architecture/`: overview and logical data-model plan.
- `docs/security/`: initial threat model.
- `docs/prompts/`: master prompt and phase prompt packs (00–21).
- `.github/workflows/`: runner test workflow.
- `docs/audit/`: introduced by Phase 00.

A complete file tree was not retrievable with the available GitHub connector. This inventory intentionally distinguishes confirmed files from inferred folders.

## CI workflow preservation

`.github/workflows/test-both-runners.yml` was read. It defines:

- GitHub-hosted Ubuntu job.
- Self-hosted Debian ARM64 job using labels `self-hosted`, `Linux`, `ARM64`.
- Manual dispatch and push-to-main triggers.

No changes are made to this workflow. It is a runner smoke test, not application CI: it does not install dependencies or run lint, type-check, tests, build, migrations, or security checks.

## Environment/configuration

A safe environment template was inspected in the PR diff. It lists Supabase URL/anon/service-role variables, credential-encryption key placeholder, provider keys (OpenAI, Anthropic, Gemini, OpenRouter), local endpoints (Ollama/LM Studio), worker DB/Redis placeholders, and log level. No secret values were requested or inspected.

## Inspection limitations

- Remote API inspection cannot determine local uncommitted changes or local branch checkout state.
- Full repository tree, package/dependency manifests, test files, deployment files, and all workflow files could not be enumerated with the available connector.
- A file fetch returning 404 is evidence of absence at that path/ref only; it is not a complete tree proof.
- CI runner health, deployment status, and live Supabase/provider access were not tested.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](../migration/BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

Tracked migration inventory at Unit 100: 222 SQL files; both original 20261214066000 files and reserved staging identity 20261215000100 unchanged. Existing 20261216000700 governance audit, 20261216000900 synthesis lineage, and 02800/02900/03000/03100 units preserved. New identities were selected after inspecting the full tracked inventory:
- `supabase/migrations/20261216003200_neural_checkpoint_receipts.sql`
- `supabase/migrations/20261216003300_neural_delegated_speech_release.sql`
- `supabase/migrations/20261216003400_neural_release_reconciliation.sql`
- `supabase/migrations/20261216003500_neural_execution_projection.sql`
- `supabase/migrations/20261216003600_neural_safe_replacement.sql`
- `supabase/migrations/20261216003700_neural_termination_history.sql`
No staging, applied-history query or replay.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](../migration/BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](../migration/BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 inventory continuation

PR #90 adds scoped planning source to the existing Python, PostgreSQL and application boundaries. The migration source inventory is 250 tracked files through `20261216006500_objective_intake_route_fences.sql`. The original audit and Batch 01 history remain in place.

[Batch 02 checklist and resume checkpoint](../migration/BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

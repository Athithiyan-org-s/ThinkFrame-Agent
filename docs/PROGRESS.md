# Project Progress

## Migration checkpoint

The current Python migration baseline and phase mapping are in
[the repository audit](migration/REPOSITORY_AUDIT.md). The original
planning checkpoint below is retained as history.

## Historical planning checkpoint

**Phase 00 — Planning and Architecture**

## Status

- [x] Repository inspected
- [x] Project vision documented
- [x] High-level architecture drafted
- [x] Supabase database plan drafted
- [x] Security baseline documented
- [x] AI provider strategy documented
- [x] Roadmap drafted
- [x] Implementation prompt library added
- [ ] Technology stack evaluated and approved
- [ ] Phase 00 reviewed/approved
- [ ] Phase 01 implementation started

## Verification

Documentation changes were committed to the `project-foundation` branch and compared against `main`. No application code or runtime tests were executed in this documentation-only phase.

## Next Action

Review the architecture and technology options, then approve the stack and MVP scope before beginning implementation.

# Development Progress

Updated 2026-11-28.

See [Prompt Stage Checklist](PROMPT-STAGE-CHECKLIST.md) for the full 00–21 tracker.

| Phase | Status                                                       | Verification                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| ----- | ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 00    | Complete                                                     | Repository/product audit reports                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| 01    | Complete                                                     | Owner-approved ADRs dated 2026-11-28                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| 02    | Complete (foundation)                                        | Application foundation and CI                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| 03    | **Complete**                                                 | Hosted Supabase project ACTIVE_HEALTHY/Postgres 17.12; migrations 001–008 (including 004) applied as recorded; six public tables RLS enabled+forced; least-privilege grants, policies, constraints/indexes, private Storage and audit foundation verified; remote synthetic tenant checks passed and rolled back; hosted types generated. See [Phase 03 report](PHASE03_HOSTED_IMPLEMENTATION.md).                                                                                                                                                                                                                                                                                                                                                      |
| 04    | **Partially complete**                                       | Hosted migrations 004 and 009–014 are recorded. Auth/profile/workspace/settings and invitation lifecycle are implemented. Migration 014 hardens public invoker-facing RPCs, private privileged implementations, durable expiry and a database-enforced 60-second resend cooldown. Current hosted read-only checks: all six public application tables have RLS enabled+forced and zero rows; four public RPC wrappers are SECURITY INVOKER; four private implementations are SECURITY DEFINER with empty search paths; anon execute is false and authenticated execute is true; security and health advisors have zero findings; three informational unused-index notices remain. Transaction-scoped synthetic invitation checks passed and rolled back. |
| 05    | **Partially complete (owner-approved sequencing exception)** | Shell implementation is committed. On head `90dd6bf`, format, lint, typecheck, 61 unit tests and build passed; Playwright failed before test execution due to duplicate test title. That duplicate is being removed and rerun. Responsive authenticated-browser verification at six widths and automated accessibility/contrast checks remain unverified. See [Phase 05 implementation report](PHASE05_IMPLEMENTATION.md).                                                                                                                                                                                                                                                                                                                              |

## Latest automated verification (Phase 05 checkpoint)

On remediation commit `5cdbe8410364faf69f69b5ba8448c5e29a8786e7`, Application CI run [46145021305](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/46145021305) passed format/whitespace, lint, TypeScript, 61 unit tests, production build, Chromium install, and 6 Playwright smoke tests. The duplicate test-title failure was fixed.

Database CI run [46145016160](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/46145016160) passed Supabase startup, migration replay/seed, DB lint, pgTAP, type generation, and generated-type/application typecheck. A duplicate run [46145021314](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/46145021314) failed during container startup because port 55432 was already in use; the parallel run on the same SHA passed. The additional duplicate Application run 46145016158 was still running when checked.

Earlier Phase 04 Application CI run [46139799192](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/46139799192) had 5 browser smoke tests pass; this is not evidence of authenticated Phase 05 shell testing. Those smoke tests do not submit real signup/recovery/invitation requests or prove email delivery.

The duplicate-test remediation has passed Application CI. Responsive authenticated-shell and automated accessibility verification remain outstanding.

## External acceptance still outstanding

- Deploy the web app to an HTTPS hosting origin and configure encrypted runtime variables. The Vercel deployment step is deliberately deferred by the owner for a later pass; no project or deployment exists.
- Configure hosted Supabase Auth Site URL/redirect allow-list, email confirmation and Auth SMTP.
- Configure Resend invitation delivery separately from Supabase Auth SMTP.
- Use controlled test accounts/inboxes to verify signup/confirmation/login, password recovery, invite delivery/acceptance/rejection, expiry, resend cooldown/token rotation, tenant/role boundaries, and logs without raw tokens or credentials.

No hosted database reset or destructive operation was performed. No production Auth/email action was triggered. The owner explicitly authorized Phase 05 development while Phase 04 external acceptance remains open; Phase 04 remains partially complete.

Phase 05 acceptance follow-up: CI confirmed the isolated Supabase stack and synthetic user fixture setup, then detected a Prettier parse error in the new axe test before lint/tests. Fixed in `f1f4b0a80bcd405d18732371861d6005e6eb3f91`; final CI re-run is pending.

CI security refinement: local Supabase startup output is suppressed to avoid printing generated service keys, and the ephemeral anon/service keys and generated E2E password are masked in GitHub Actions logs. No secrets are committed.

## Authenticated E2E remediation update

The first full CI browser execution exposed a real public-environment bundling defect: the client helper passed the complete `process.env` object to validation, preventing Next.js from statically replacing `NEXT_PUBLIC_*` variables in the client bundle. The authenticated browser therefore displayed a missing Supabase configuration alert and all login-dependent scenarios failed before authentication. Fixed in `env.ts` by referencing each public variable directly, with a regression unit test. Re-run CI on the fix commit is required before acceptance. Responsive and axe tests did not reach their intended authenticated states in the failed run; no responsive/accessibility pass is claimed.

The latest Application CI attempt failed during Supabase CLI setup because `supabase/setup-cli@v1` resolved `latest` through GitHub and encountered an API rate limit. Both CI workflows have been updated to `supabase/setup-cli@v3` pinned to `v2.stable`; final workflow-fix SHA verification is pending.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](migration/CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.

## Strict-free quota lifecycle candidate

Checkpoint 03 passed all four exact-head hosted workflows at `4a3b286f`.
Checkpoint 04 extends the existing PostgreSQL reservation lifecycle and
adds a fail-closed Python policy boundary. See the
[checkpoint 04 report](migration/CHECKPOINT04_EXECUTION_POLICY.md) for implementation and verification status.
No live inference is authorized; durable recovery scheduling and verified
credential provenance remain separate acceptance gates.

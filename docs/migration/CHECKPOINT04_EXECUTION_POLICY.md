# Checkpoint 04: strict-free policy and durable quotas

## Baseline and scope

This candidate stacks on the Checkpoint 03 verified head
`4a3b286fb3c9a530029d3a473971391720e36390`, tree
`2fcf7b833ed36aa0b276349706c4b637d1cafb45` (PR #54).

- [Python CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334333): 221 tests passed, pinned Ruff, dependency audit with no known findings, Docker build.
- [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334385): passed.
- [Database CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334323): passed.
- [Runner verification](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334365): passed.

Checkpoint 03 is verified but remains a draft awaiting integration review.
The migration integration branch remains at accepted Checkpoint 02.
Phase 04 hosted Auth/email and Phase 05 release gates remain open.

## Python policy boundary

AccountEvidence, ModelEvidence and evaluate_eligibility separate discovered
models, catalog zero-price candidates and independently verified free
eligibility. Expired, stale, future, mismatched, paid, trial or unapproved
evidence fails closed. FreeExecutionPolicy always denies execution.
QuotaCoordinator delegates reservation and lifecycle transitions to an
injected trusted RPC boundary. It returns stable results with executable
always false, sends no prompts, and never retries ambiguous outcomes.

The production private core retains its public-key plus caller-JWT boundary.
No service-role key is introduced in production. The test-only disposable
RPC adapter is excluded from the image. A production trusted RPC client,
credential vault binding/provenance, live account verification, explicit
authorization, worker recovery and the execution transport remain gated.
Do not wire real execution or treat a CLAIMED or RESERVED response as
permission to call a provider.

## Durable SQL candidate

Additive migration 20261206051900 extends the existing free account and
quota reservation tables; no second accounting store. Existing RLS,
service-only access and original atomic reservation RPC are preserved.
The new SECURITY INVOKER RPCs bind the account to a verified opaque
credential reference, serialize reservations on the account row, require
fresh registry and model evidence, enforce request identity and recheck
membership and evidence before the bookkeeping claim. Legacy reservations
cannot claim through the new interface.

Reservation states are reserved, claimed, cancelled, expired, ambiguous
and settled. Expiry and cancellation after claim conservatively retain the
account cap. Incomplete/unknown cost remains ambiguous; reconciliation
requires complete reported usage, reported zero cost and a trusted
reconciliation reference. Duplicate settlements do not overwrite usage.
A reconciliation reference does not itself verify a provider receipt;
trusted provenance remains a release gate. No automatic refund or retry.
Recovery transitions are explicitly invoked; no background worker is
started. No live account or model evidence is provisioned.

## Verification

183 focused local Python tests passed (78 discovery, 73 gateway and stream,
32 policy and RPC boundary tests). Local Python compilation passed. Added
34 pgTAP assertions and a concurrent Python-to-PostgreSQL RPC test for
same-request duplication, cap exhaustion, claims, cancellation and
idempotent reconciliation, restricted to the disposable GitHub-hosted
Supabase loopback service. PostgreSQL and full pinned toolchain are not
available locally. Hosted migration replay, database lint, pgTAP,
concurrency checks, generated type checking, application/browser,
Python and hosted-runner CI on this exact candidate are required.

This migration was prepared as a source candidate because the local
Supabase CLI is unavailable. It is not applied to the connected project.
Do not apply hosted migrations, deploy, integrate PR #49 into Develop or
make any live provider calls without separate owner approval.

## Accepted integration

PR #55 was fast-forwarded to the migration branch at
`0027955941129a743cfcde12c9b734268aee6707` after all exact-head hosted
checks passed. The disposable guard derives its API port from checked-in
configuration and requires a GitHub-hosted CI runner and the exact local
origin. Python CI passed 269 tests. Database CI passed 133 pgTAP assertions,
concurrent reservations, duplicate claims, cancellation, cap enforcement,
usage reconciliation, and existing tenant-isolation checks.

- [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47613645179)
- [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47613645224)
- [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47613645155)
- [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47613645180)

No hosted migration or live execution is approved by this integration.

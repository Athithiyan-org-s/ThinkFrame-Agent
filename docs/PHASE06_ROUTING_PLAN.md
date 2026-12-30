# Phase 06 — Compatible routing and fallback

Status: implementation candidate; local focused tests passed, full CI pending.

## Scope and baseline

Build on the existing Python-first migration branch at
`9592e066dc0ef1d8784dc34d49ef4a687f155da1`. Reuse the exact retry module
and test blobs from PR #65, rather than create another policy.
All seven push and pull-request workflows on PR #65 head
`8ab67fbf27d22b67e377e4fea624e76479fd1c10` passed, including Application,
Database, Python Core and hosted runner verification.

Phase 04/05 final acceptance is deferred until after Phase 21 implementation
by owner direction. Keep security and automated regression checks active.
Production release still requires integrated verification and approval.

## Contract and safety

- Accept only trusted server-owned candidate snapshots bound to the exact
  request, user and workspace. No public API or raw credential is accepted.
- Reuse existing account/model evidence evaluation; no paid, trial, local
  or unknown hosted route is eligible. The current evaluator only supports
  OpenRouter evidence. Direct-provider discovery is not execution access.
- Require text input, text output, streaming and known output/context limits.
  A server-produced conservative token bound must include message framing;
  no character-based estimate is invented by the planner.
- Filter by a healthy observation no more than 30 seconds old and positive
  available request capacity. These snapshots are advisory, not quota grants.
- Rank by trusted priority, then reported remaining capacity, then stable
  provider/model/account identity. Explicit model and credential selection
  is preserved unless automatic routing has been expressly selected.
- A fallback requires bounded retry advice, a consistent attempted-route
  history and remaining deadline. Exclude attempted routes; a current
  rate-limit failure excludes that account. Respect Retry-After through the
  reused helper. Recheck evidence freshness at the proposed retry time.
- Unknown dispatch or partial output requires reconciliation, not replay.
  Never replan after cost, credential or other terminal failures.
- A successful plan remains non-executable. Future runtime integration must
  generate a fresh attempt identity for fallback, repeat authorization and
  obtain an atomic durable quota reservation. The existing deny policy
  remains unchanged.

## Verification

The 53 new targeted pytest cases passed locally on Python 3.13.5,
Pydantic 2.13.5 and pytest 9.0.2. Exact copies of the migration branch's
provider contracts and execution policy, and PR #65's retry helper, were
checked against their Git blob hashes before testing. The two new code
blobs match the locally tested hashes. This is synthetic evidence only;
no live provider or actual tenant authorization was tested by this module.

## Remaining work

Implement trusted candidate readers and credential provenance, model-specific
token bounds, durable health/cooldown observations, quota reconciliation
and a gated execution transport. Revalidate account and model free terms
before enabling real providers. Integrate this candidate and PR #65
without duplicating their shared retry files. Resolve any concurrent changes
on the Python migration branch through review. Full pinned Python,
Application, Database and hosted runner CI must pass on the candidate.
No live provider calls, paid usage, hosted mutations, merges or deployments.

## Health follow-up

The stacked [provider health candidate](PHASE06_PROVIDER_HEALTH.md) adds
account-health projection to the existing planner and a revision-checked
persistence contract. Durable storage and trusted observations remain open.

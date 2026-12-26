# Checkpoint 02: provider discovery recovery and integration

The initial candidate report below is retained as historical evidence.

Baseline: a6f6b92c82db0848b076bbb9c155d9ea621e965f. Develop observed at bc8cdab35b89ed425254f18fb63773ac3edaf5e3. PR #49 remains draft. The merge of #47 is an ancestor. Develop has 39 independent commits and the migration branch has nine since their common ancestor; reconcile before integration.

## Compatibility matrix

| Responsibility                                       | Published owner                   | Candidate / next gate                                                   |
| ---------------------------------------------------- | --------------------------------- | ----------------------------------------------------------------------- |
| Groq direct catalog                                  | Python opt-in, TS fallback        | Preserve; consolidate defensive transport later                         |
| OpenRouter public catalog                            | TS catalog.ts                     | Local Python candidate; cache, bridge and shared fixture parity pending |
| Gemini direct catalog                                | TS direct-catalog.ts              | Local Python candidate; private operator route and bridge pending       |
| Registry read and refresh                            | TS registry.ts, existing SQL RPCs | Preserve scoped privilege boundary; Python migration pending            |
| Inference policy                                     | TS policy.ts denies all           | Preserve denial; durable authorization pending                          |
| SSE decoder                                          | TS stream.ts                      | Offline Python port pending                                             |
| Workspace detail, settings, memberships, invitations | TS and SQL                        | Preserve existing SQL invariants; migrate incrementally                 |
| Browser authentication and rendering                 | Next.js                           | Remain TypeScript                                                       |

Candidate adapters are not connected to FastAPI routes or Next.js. No real provider calls. The candidate intentionally rejects duplicate JSON keys, nonfinite constants, unsafe token counts, ambiguous expiry and cumulative Gemini payloads over 8 MiB. It uses Python lexical ordering rather than JS locale ordering; verify bridge ordering and shared contract fixtures before cutover. Official provider protocol verification remains a gate. No new database schema, configuration, dependencies or inference authorization. Rollback for this candidate is simply not applying the additive files.

## Verification

52 focused tests passed using Python 3.13.5, pytest 9.0.2, HTTPX 0.28.1 and Pydantic 2.13.5. Compilation passed. This is not the repository's pinned environment. Global pip check reports an unrelated moviepy/Pillow conflict. Direct git clone failed DNS resolution; no full checkout, Ruff, pnpm or Docker is available. Full local and hosted candidate verification has not occurred. Do not publish as verified.

Existing baseline hosted runs: [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47601908922), [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47601908921), [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47601908985), [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47601908923). All passed. PR description updated to reflect this existing evidence only.

## PR #27 reconciliation (metadata-level)

Preserve typed agent/run/event contracts, tenant-scoped durable records and lifecycle constraints subject to source review and migration replay. Do not import the legacy direct inference route. Worker claiming, leases, budgets, recovery, approval/resume, atomic event append and cancellation races remain open. PR #27 untouched. Phase 04 hosted email/auth and Phase 05 acceptance remain open. No phase completion claimed.

## Recovery and integration candidate

The exact original six files were recovered and verified by Git blob hash
in commit [6b7d1b3](https://github.com/Athithiyan-org-s/AI-Agent/commit/6b7d1b3b92d2961f80da46cd3aab380199807bda)
on `feat/polyglot-checkpoint02-validation`. Its parent
[c0cf755](https://github.com/Athithiyan-org-s/AI-Agent/commit/c0cf755e589bac4d2a708e98c7e1b79c20db1e6a)
is a verified two-parent reconciliation of the reviewed migration and
Develop heads, including all seven Develop-only changed paths. The central
draft PR #49 remains unchanged; focused draft [PR #52](https://github.com/Athithiyan-org-s/AI-Agent/pull/52)
targets the migration branch.

The follow-up integration adds operator-only OpenRouter and Gemini routes,
separate default-off web/core switches, strict bridge checks, shared wire
fixtures and Docker packaging. The existing Groq route uses the shared
operator guard; existing registry RPCs and inference denial remain intact.
The recovered 52 tests and 26 new route/contract tests passed in the
available local Python environment. The pinned full suite, schema drift,
TypeScript checks and browser/database verification require hosted CI.
The shared fixtures cover common parity cases, not every upstream edge
case. Do not enable the switches or integrate before exact-head acceptance.

Provider protocol references reviewed on 2026-12-06:

- [OpenRouter list models](https://openrouter.ai/docs/api/api-reference/models/get-models)
- [Gemini model resources](https://ai.google.dev/api/models)
- [Gemini API key handling](https://ai.google.dev/gemini-api/docs/api-key)
- [Groq models API](https://console.groq.com/docs/api-reference)

No real provider calls, hosted database changes or deployment. The
rollback is documented in the private core README.

## Provider HTTP acceptance follow-up

The reviewed validation head 2d4997c passed all four hosted workflows.
The remaining boundary test invokes the actual Next.js route handlers and
a running private FastAPI service over loopback HTTP. The fixture injects
only synthetic provider responses through HTTPX MockTransport. Web fetches
are restricted to the loopback core except for mocked rollback responses.
Auth and RLS are separately covered by the disposable Supabase and browser
suites; the HTTP test injects verified and unverified identity fixtures.

The new checks exercise all three providers, shared metadata, duplicate
handling, unknown pricing, disabled switches, explicit rollback, missing
keys, operator and workspace denial, malformed responses, timeout mapping,
rate limits, Gemini pagination loops and direct caller cancellation.
The private discovery routes cancel and join upstream work on disconnect.
Groq now shares strict JSON decoding with the other adapters. No provider
execution or hosted database changes are included. Exact-head hosted CI
and the new boundary test must pass before integration.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.

# Phase 06 — Consolidated gateway candidate

The active single-Gemini scope and [ADR-008](architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern this report. Historical multi-provider work is evidence only. The combined 2026-12-07 candidate preserves the accepted gateway migration and applies the Gemini changes as a new forward migration; fresh replay, upgrade and integration checks are required. No live inference is authorized.

## Current Phase 06 scope — Gemini only

The owner narrowed Phase 06 to one eligible Gemini text model with
user-provided API keys (BYOK). The previous bulk-model and multi-provider
implementation target is retired. Existing adapters and historical
verification evidence are preserved, not additional acceptance gates.
Use the [revised Phase 06 prompt](prompts/PHASES-00-07.md),
[implementation roadmap](requirements/ai-model-integration/10-implementation-roadmap.md)
and [acceptance criteria](requirements/ai-model-integration/09-testing-and-acceptance.md).
Strict free-only execution, tenant isolation, secure credentials and
full integration verification remain mandatory. Phase 06 remains in
progress; this scope change is not evidence of completed implementation.

Status: consolidated implementation candidate; NOT live execution or
Phase 06 completion. Owner requested all 6.1–6.12 remaining work together.
Base is the accepted migration head `bf0b83545083340b83a2ab034de5d299767ee3b8`,
which already reconciles retry #65, routing #67 and health #68 through #69.
Preserve existing work and PRs; no merge or deployment.

## Reconciliation and verified migration

PR #70 Database CI [47626453256](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626453256)
passed all 177 pgTAP assertions, disposable concurrent health CAS, reconnect
and cooldown persistence, and generated-type parity. The CLI-generated
migration `20261206081022_phase06_provider_health_store.sql` is committed
using the same validated SQL blob. No temporary health staging is retained.
PR #70 Python CI failed only Docker packaging, not pytest or Ruff. Reuse
the newer migration branch allowlist and add the health-store and runtime
modules to both Docker COPY and allowlist, retaining dashboard.py.

## Requirement crosswalk

- **6.1:** Existing Python contracts, discovery registry and bounded transport. Remaining: Exact-head CI.
- **6.2:** Private Vault binding, verification metadata, rotation/revocation, audit and redacted resolver. Remaining: Disposable Vault SQL tests; dedicated privileged broker and real credential provenance.
- **6.3:** OpenRouter discovery, persistent registry, explicit free-variant mock transport and reserve/claim/settle rehearsal. Remaining: Verified upstream endpoint/price/account evidence and approved live dispatch.
- **6.4:** Gemini/Groq discovery, fixed-origin mock text transport, metadata persistence. Remaining: Direct-provider account/credential/quota evidence and live free-only execution.
- **6.5:** Existing OpenRouter normalized rows plus metadata-only direct snapshots in the same snapshot table; operator publication, authenticated read, Python reader. Remaining: Migration and CI, approved refresh scheduling.
- **6.6:** Existing strict-free deny policy; paid, trial and unknown models denied; no real network inference. Remaining: Independently verified callable free models; production execution authorization.
- **6.7:** Existing durable quota lifecycle, retry/backoff and reconciliation. Remaining: Real account/model/user quota dimensions and trusted recovery.
- **6.8:** Existing compatible deterministic routing, explicit selection and bounded fallback advice. Remaining: Trusted candidate readers; no automatic replay after ambiguous dispatch.
- **6.9:** Existing OpenRouter/Groq/Gemini stream decoders; fixed mocked HTTP transport and cancellation. Remaining: Approved real streaming endpoint and disconnect/worker recovery.
- **6.10:** Existing account circuit breaker and verified persistent health migration. Remaining: Trusted live observations, review recovery and cross-worker reconciliation.
- **6.11:** Existing reservation ledger, scoped exact-decimal usage report and opt-in read API; redacted rehearsal result. Remaining: SQL/HTTP CI and real telemetry/reconciliation provenance.
- **6.12:** Existing CI gates and new synthetic provider runtime, RLS, vault, catalog and usage tests. Remaining: All exact-head CI and controlled live acceptance.

## Security and operation

Secrets remain in Supabase Vault, encrypted by the extension. Operators
create keys through the approved Vault interface, bind opaque secret IDs
with the private SQL lifecycle, independently verify credential/account
terms and set the appropriate evidence. Rotation and revocation disable
the account and invalidate current billing and credential verification;
old Vault bindings are not reused. Audit records contain opaque references,
not keys. No public function returns decrypted secrets; anon, authenticated
and Data API service_role cannot execute the private resolver. An isolated
privileged broker with independently reviewed grants and provenance is
still needed before any runtime use. Do not expose Vault or private schemas
in the Data API or update a bound Vault secret in place. Revoke old upstream
credentials using the provider's approved controls.

Use the existing operator-only direct catalog endpoint to refresh metadata.
When both AI_DIRECT_DISCOVERY_ENABLED and AI_PERSISTENT_CATALOG_ENABLED
are enabled, it publishes direct metadata via the service-only RPC. The
authenticated models route may select provider=gemini or provider=groq
and candidatesOnly=false. Direct records always have unknown eligibility;
no direct inference is enabled. No stale or paid fallback.
PYTHON_USAGE_READS_ENABLED remains default false on web and core. The
caller-authorized usage RPC and Python read API from PR #71 are canonical.
Token totals are exact strings; unsettled execution and unknown cost are
not reported as confirmed settlement. No service-role usage overload is
installed in the unreleased combined migration.

The Python runtime is explicitly a rehearsal: it accepts only
httpx.MockTransport, uses the actual provider stream decoders, and
exercises the existing strict-free planner and quota coordinator. It
cannot contact a provider. No production route is registered. A new
reservation and claim are required, duplicate/unknown outcomes stop,
and a complete reported-zero settlement is required before returning
synthetic output. Cancellation after claim is conservative, not a
refund. Never treat fixture evidence or a reservation as a live grant.
No real prompt, API key, provider call or payment occurred.

## Reconciled candidate

The migration-owned branch preserves the #71 reporting boundary, the
identical #72/#73 health migration, and #73 conflict/read-back behavior.
The #72 scoped quota and recovery additions remain intact. Generated types
must be regenerated for the combined schema before acceptance.

## Verification

Local Python 3.13.5, Pydantic 2.13.5, HTTPX 0.28.1, pytest 9.0.2:
41 new runtime cases plus 125 prior health/routing/store cases passed
(166 total). Exact existing source blob hashes were checked for provider
contracts, policy, routing, retry, health, storage, catalog JSON and
stream decoding. The new runtime and test blobs match tested hashes.
New direct-registry reader tests, web routes and SQL tests require CI.
Database CI 47627610767 passed migration replay, lint, 207 pgTAP
assertions, Auth/RLS and durable health integration, generated-type
creation and app type-check. The final parity check found three nullable
direct_catalog type differences. Python CI passed 629 tests and Docker
packaging. Application CI stopped at formatting. This follow-up commits
the exact CLI-generated migration 20261206082339_phase06_gateway_completion.sql
with the already tested SQL blob, removes temporary staging and corrects
nullable type declarations and formatting. Exact-head CI is required.

Official references reviewed 2026-12-06: [Supabase Vault](https://supabase.com/docs/guides/database/vault),
[API grants and RLS](https://supabase.com/docs/guides/api/securing-your-api),
[OpenRouter free-model policy](https://openrouter.ai/collections/free-models),
[OpenRouter provider selection](https://learn.openrouter.ai/courses/control-routing/provider-selection),
[Gemini text API](https://ai.google.dev/api/generate-content),
[Groq API](https://console.groq.com/docs/api-reference).

## Non-negotiable release gates

Do not mark Phase 06 complete: actual account/endpoint billing safety,
per-model eligibility, credential broker, production transport, direct
quota support, recovery scheduling, trusted health and reconciliation,
provider-side free pricing enforcement and 200+ individually verified
hosted-free models remain unverified or incomplete. No paid or trial
fallback, hosted migration, deployment, secret provisioning or merge is
authorized. Phase 04/05 final acceptance is deferred until after Phase 21
implementation; automated security and regression testing continue.

## Initial-provider integration follow-up

DeepSeek and Gemini are the first direct-provider test targets. Reuse the
two existing Vault records rather than duplicating provider secrets.
DeepSeek's official [API pricing](https://api-docs.deepseek.com/quick_start/pricing/)
is paid; Gemini's [pricing](https://ai.google.dev/gemini-api/docs/pricing)
depends on model and project billing configuration. Neither is authorized
for real inference by this change.

- Extend the Python and shared model/provider contracts, fixed DeepSeek
  metadata GET adapter, registry reader, operator discovery bridge and
  authenticated catalog pagination. Direct catalog snapshots remain
  unverified and non-executable; the registry supports 2,000 models per
  provider snapshot with bounded pages. No hardcoded DeepSeek model list.
- Reuse the existing text transport and stream decoders for synthetic
  DeepSeek and Gemini tests. Reasoning-only deltas are not emitted as
  answer text. Provider token usage is retained but unknown cost never
  becomes reported-zero cost.
- Add a private, audited, least-privilege catalog credential reader with
  separate database role, validated account/credential/provider binding,
  expiry, and TLS-verified parameterized SQL transport. Default off.
  A broker failure cannot fall back to an environment credential.
- Preserve the OpenRouter reservation lifecycle, with a bounded batch
  expiry operation that never replays requests or refunds quota. A
  scheduler is not activated. Direct accounts are database-disabled for
  inference until provider-specific evidence and quota integration exist.
- Add synthetic Python tests and database assertions including a
  1,000-model catalog pagination/storage case. These are test targets,
  not a claim of 1,000 available or verified-free hosted models.

The completion migration is still an unmerged draft; these changes
extend it before release and require fresh CI and generated-type parity.
Prior CI evidence only covers the earlier SQL blob.

### Controlled configuration after review

After approval of the database migration and privileges, an operator
must bind the existing Vault secret identifiers to separate provider
accounts and independently verify the bindings. Provision a dedicated
database login inheriting only the catalog reader role; use TLS and
the server-only configuration in .env.example. Enable both private
Python and web catalog switches for the selected provider and Vault
mode. Keep all inference disabled. Validate metadata retrieval first.
Never read or print the raw Vault values during setup.

Live Gemini generation requires independently established free-only
billing and model eligibility plus provider-specific durable quota
authorization, production transport, settlement and integration tests.
DeepSeek generation remains blocked under the strict-free policy.
A catalog credential is not an inference grant. The 200+ requirement
is registry capacity and adapter extensibility now; individually
verified-free availability is a separate operational target. No real
API key provisioning, paid usage, hosted migration or deployment is
part of this PR.

## Scoped quotas and maintenance follow-up

The prior head `4e3d127334a03b59e3f0632989ab3bee31f42186` passed
both Application CI jobs and Database CI 47632039260, including all
222 pgTAP assertions, disposable integration and generated-type parity.
Python reported 646 passes and one OpenAPI mismatch. The contract-only
follow-up `77840e4b72ae9d368fbba5656f471413acaa28ea` passed
Python Core CI 47632623205, including Docker verification.

The new scoped reservation path requires current provider, model,
workspace and user request/token ceilings simultaneously, in addition
to the existing account cap. It charges all four scopes transactionally
under ordered locks and records an immutable per-request charge. A
matching scoped claim checks the original windows and token bound;
unknown or missing limits fail closed. Existing account-only RPCs
remain for offline rehearsal compatibility and are not production
authorization. The Python ScopedQuotaCoordinator selects the new RPCs
without fallback. The token ceiling must come from a trusted
provider-aware conservative estimator; caller-supplied estimates
cannot authorize inference.

The unmerged completion migration has been extended in place because
it has not been released. New tests and exact-head database parity must
pass before any hosted application. No default quota limits are seeded,
no automatic replenishment is enabled, and the currently supported
reservation provider remains OpenRouter only. Gemini requires a
provider-specific entitlement and ledger implementation.

A default-off internal POST recovery endpoint accepts only a dedicated
scheduler credential, invokes one fixed 100-row batch, validates
aggregate counts, and never replays an ambiguous dispatch or refunds
capacity. Recovery acquires account locks in consistent order. After
approval, a trusted scheduler can invoke the endpoint using a separate
server-side bearer credential. No scheduler is activated or hosted
configuration modified in this PR. The current recovery job handles
ledger expiry, not live provider probing or ambiguous-cost reconciliation.

Acceptance for this follow-up: Python contract/unit/build checks,
database replay, quota isolation and RLS tests, generated type parity,
and application lint/test/build/browser checks. Provider/model/user/
workspace caps have authored regression coverage; real cross-account
concurrency and operational scheduler acceptance remain required.

## Gemini-specific scoped execution bookkeeping

At the previous reconciled head, Database CI 47633027394 passed all
249 pgTAP assertions, integration and type parity; Python CI and hosted
runner verification passed. Application CI 47633023334 failed formatting
of the private OpenAPI JSON and recovery route. The follow-up restores
the compact JSON arrays and wraps the recovery authorization call.
No test or validation gate is removed.

The candidate now extends the existing reservation ledger for Gemini
without treating discovery as verified pricing. Gemini catalog identities
are normalized with zero_price_candidate=false; the existing public
registry remains metadata-only. A separate private, operator-only,
credential-bound project attestation requires billing disabled and expires
within one hour. A Google project number is unique across accounts.
Rotation/revocation invalidates project proof transactionally. Model
entitlement and current catalog support for generateContent are checked
separately; membership, account limits and all four quota scopes apply.
The legacy unscoped reservation remains OpenRouter-only. Claims recheck
project proof, current model evidence, credential, quota windows and
original scope charges. Unknown Gemini cost stays ambiguous: a provider
stream's token counts are not a monetary zero report. No live grant
is returned and no new inference route is exposed.

Python adds typed Gemini project evidence to account eligibility and
extends the scoped quota coordinator; no environment-key fallback is
introduced. Synthetic tests exercise absent, expired, future, mismatched,
revoked and billing-enabled evidence, model entitlement, duplicate claims,
quota accounting and refusal to invent zero cost. The 27 new pgTAP
assertions and new Python cases require exact-head CI. This extends the
existing unreleased completion migration, not a hosted database.
The operator proof is a limited-duration attestation, not an automated
Google billing verification. Production authorization requires trusted
billing-status provenance and enforcement, credential broker wiring and
real upstream transport with safe settlement; no actual account or model
is enabled, no scheduler is activated and no paid inference is attempted.

## Reconciled verification

Gemini candidate head `8420781c2319d8e505a26d5b534a86d639807c7f` passed Python Core CI
47633758585 and Database CI 47633758574 (276 assertions, including
all Gemini tests). Application CI 47633758711 stopped on formatting
of the recovery route. The newer migration base `41589498d9108c9db9e6b03cf1831e3dbe6e8f28`
already incorporates the earlier gateway foundation, formatting fix,
caller-scoped usage API, dashboard and additional health regression tests.
Use that base tree as the canonical reporting and packaging implementation.
Carry forward the Gemini authorization, scoped quota ledger and tests;
remove the obsolete service-role summary from the unreleased migration.
Preserve caller-auth integration tests and exact generated RPC types.
No live dispatch is enabled. Exact-head integrated CI remains required.

## Scoped runtime and redacted telemetry

The synthetic runtime now accepts exactly one quota path. For the
scoped path it selects the compatible target using existing health and
eligibility checks, derives a conservative total token ceiling from the
trusted candidate input bound plus the output cap, and constructs a
fresh scoped coordinator for reserve and claim. It never falls back to
the legacy quota RPC. Invalid bounds, missing quota, uncertain claims,
cancellation and incompatible targets stop without further dispatch.
Observed token counts over a reserved bound force unknown-cost
settlement and withhold output. Gemini's unknown monetary cost likewise
never produces a zero-cost settlement. Each result includes synthetic
monotonic elapsed/first-text timing, processing phase, observed token
counts, dispatch-attempt and reconciliation flags. These are redacted
in-memory rehearsal measurements, not actual provider telemetry; no
synthetic health or billing data is persisted to hosted infrastructure.
Automatic routing remains a single compatible selection, not an
automatic replay. Real credential loading, trusted token estimation,
fallback orchestration, production transport and operational metrics
persistence remain release gates.

The existing credential-bound durable health store additionally accepts
Gemini accounts using the same CAS, scope checks and review latches.
This extends the unmerged gateway completion migration only; new
regression assertions require disposable CI. No live probing or automatic
recovery scheduler is activated. No provider keys, real calls, hosted
migrations or deployments are part of this change.

## Claim-bound runtime credential broker

The reconciled scoped runtime head `9bb8e8ca8781c65d4f17a453e98eb8e1d20df5b8` passed all seven
push and pull-request workflows, including Python Core CI 47634574682,
Database CI 47634574623 and Application CI 47634574643.

The next candidate introduces a private Gemini-only SQL broker. It
requires a current credential-bound healthy snapshot, exact scoped
reservation identity and token ceiling. The existing atomic claim
rechecks membership, quota, model evidence and expiring project billing
proof. Only a new successful claim may return a Vault secret, with a
short lease capped by both claim and health expiry. Repeated claims,
missing keys, revoked bindings and changed evidence cannot release a key.
A missing key or expired lease aborts the transaction. The audit event
contains only opaque request/account/credential references.

The new no-login group has execution permission on the single private
claim function, not direct Vault access, raw resolver access or Data API
membership. No login or membership is created in the migration. The
Python broker uses parameterized SQL, a separate dedicated-login DSN,
verified TLS, bounded timeouts, strict response identity/lease validation
and redacted SecretStr values. Unknown outcomes are not retried and
cannot fall back to catalog or environment API keys. Configuration is
default off; neither the production application nor the rehearsal
dispatch path invokes this connector. A returned credential explicitly
does not constitute permission for live inference.

Local isolated validation: 34 Python cases passed using synthetic
query responses and a matching request-contract schema; both uploaded
source and test blobs were checked against the local Git object hashes.
The dedicated role, private claim function and 22 new synthetic SQL
assertions extend the unreleased gateway completion migration and require
fresh disposable CI. Real dedicated-login/TLS connectivity, operator
grant, trusted billing provenance, provider-side restrictions, final
transport orchestration and external cost reconciliation remain release
gates. No hosted migration or secret retrieval has occurred.

## Claim-bound Gemini streaming pipeline

The preceding broker candidate `b08dcc526d336282eb76f977b72f6ee038e58abb`
passed Python Core CI and Database CI (334 pgTAP assertions).
Application push CI passed; the PR application run failed one browser
test in Help & Support navigation (25 passed, 1 failed). The
`8b05d9da7fd63f26e2ad74634386a1bed828bd59` migration base advanced with
Model Hub and durable workers, and all seven base workflows passed.
Reconciled the overlapping environment and Docker packaging files,
preserved both implementations, and did not weaken the browser test.

The next isolated pipeline in gemini_runtime.py exercises the entire
Gemini-specific sequence against trusted fixtures: validate pinned
model and tenant, select the healthy eligible route, derive the
conservative token ceiling, reserve scoped quotas, recheck evidence,
invoke the atomic claim-bound broker once, parse bounded HTTP SSE,
and record unknown-cost settlement. The wire request is fixed to the
Gemini HTTPS endpoint and API-key header, with redirects and environment
proxies disabled. Cancellation and monotonic deadline span header wait
and response body; the remaining credential lease caps the deadline,
and stream events recheck lease expiry. No HTTP retry, legacy claim,
catalog-key fallback or automatic quota refund is used. Denied or
uncertain claims are left for durable expiry; a known claim can be
cancelled conservatively on interrupted execution. No response text is
released while monetary cost remains unknown, even if a test backend
incorrectly reports settled. Redacted timing, token and reconciliation
metrics reuse the existing rehearsal result type.

The public entry requires exactly HTTPX MockTransport and an injected
fixture query. It does not use the real database connector, a production
HTTP transport, a browser API or worker startup hook. The actual live
dispatch gate remains closed. Gemini billing attestations are not
automated provider billing verification. Remaining release work:
independent billing provenance and provider-side controls, trusted
token estimation and live health, audited deployment configuration,
production dispatch authorization and external cost reconciliation.
The one-shot broker does not revoke a key already held in process.

Both source and test files passed local syntax compilation and were
verified by exact Git blob hashes. Four isolated checks of the actual
cancellation helper passed: success, timeout cleanup, cancellation
cleanup and pre-cancellation denial. The 22 authored integration
cases exercise the real repository contracts and decoders in CI; full
local integration could not be run because the authenticated repository
is available through the GitHub connector rather than a local clone.
All new exact-head checks must pass before acceptance.
No hosted database changes, real credentials, network inference,
deployment or merge into the integration branch were performed.

## Gemini-only BYOK connection implementation

The owner-approved revised scope removes the bulk model count and other
provider integration requirements. Documentation head `770cecc7ddf6dcaa896aaa73d6f6a57d2ede7b33`
passed all seven workflows. This implementation candidate adds the
missing authenticated user connection path instead of requiring a shared
owner API key.

- Account settings links to Connect Google Gemini for the active
  workspace. A masked key field submits through the authenticated web
  route; the UI never persists or redisplays the key, and displays only
  disconnected, pending, verified or expired credential status.
- The private Python API verifies the caller bearer with Supabase Auth,
  accepts bounded strict JSON and calls a dedicated, parameterized SQL
  write boundary over verified TLS. A revision check and save cooldown
  prevent stale or repeated replacements. Cookie-authenticated writes
  require exact same-origin requests. Error responses are sanitized and
  an uncertain write must be followed by a status refresh, not replay.
- The private database ownership table binds a Gemini account, credential
  and configured model to one user and workspace. The existing Vault
  lifecycle encrypts new secrets. Replacement/disconnect revoke the old
  binding and remove its encrypted value; owner/workspace deletion
  cascades through the cleanup trigger. No shared organization
  connection or platform-owner fallback is allowed.
- Existing Gemini reservation and claim checks require exact owner,
  workspace and model binding. The legacy global catalog broker cannot
  retrieve an owned key. Existing other-provider adapters and their
  regression tests are preserved, not expanded. In BYOK mode the legacy
  Model Hub entry and catalog route direct users to Gemini settings.
- This is a credential connection candidate, not a live authorization.
  The new SQL writer has no login or direct Vault read grant. Both web
  and core switches are default off. Set a reviewed Gemini model ID
  explicitly; no model eligibility is inferred from that setting.

### Validation and remaining gates

Added 24 disposable pgTAP assertions, Python API/broker cases and five
web route tests. Updated the prior synthetic Gemini runtime fixture to
include an explicit owner binding. The existing unreleased completion
migration is extended in place, preserving its history and all hosted
data. The private tables require no public generated-type additions.
Updated the private OpenAPI contract and Docker allowlist. Full
repository and disposable database execution are required on the new
commit; local authenticated clone, exact pinned runtime and Supabase CLI
are unavailable in this session. No claim of passing unexecuted tests.

Before activating real key submission, approve migration replay and
restricted writer-login provisioning, validate database parameter and
audit/proxy log redaction (the connector rejects unsafe parameter
logging), configure the selected model and test the real TLS boundary.
Saving creates a pending-verification connection. Independent
credential/model metadata verification, Google project binding and
billing evidence, trusted runtime candidate resolution, production
streaming authorization and external monetary cost reconciliation
remain required. No real key is accessed or submitted, and no inference,
hosted migration, grant, merge or deployment is performed by this PR.

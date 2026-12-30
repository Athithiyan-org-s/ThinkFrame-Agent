# Python-first migration execution ledger

Checkpoint: 2026-12-06. Central PR #49 remains open and draft. Develop is c7127375db1b47d723c8cad25d9390b2d46ccc2b; its branding is preserved. Accepted migration head eaba01c51f1160af0790e2350b6b4c30e750b73f (PR #75). No production cutover, hosted database changes, live inference, external actions or production workers authorized.

The [technology stack completion checklist](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md) tracks the owner-approved eight-sprint architecture delivery and completion evidence. This ledger remains the historical source of migration workstream evidence; use the checklist for remaining sprint tasks and keep the two records aligned.

S1-03 integration checkpoint (2026-12-07): owner-approved PR #83 source `86ebf54f8821a15858224ccfdcdc93b71eb34390` was merged into `develop-python-first-polyglot` at `41ba34ad168af25ce5cd72266b3824c2eca6bd34`, retaining both histories and the exact approved tree. The fresh regression and checklist integration gates are not yet accepted; see S1-03 for exact source, run links, verified counts, outstanding checks and rollback. PR #49 remains draft. Existing Phase 04/05 external acceptance and all production/live approval gates remain open.

## Workstreams

### M01 Organization activity

- Status: Integrated, PR #66 merged by non-forced fast-forward.
- Accepted head: 4c460ba2ccb78d557733c30e8758f32e849ce19e.
- Tree: 919b6d97371f7771ff4aae59341b86d76f54e340.
- Verified Python [47630717626](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47630717626), Application [47630717702](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47630717702), Database [47630717628](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47630717628), Runner [47630717646](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47630717646).
- Actual results: 573 Python, 284 ordinary web, 16 dedicated provider HTTP, 26 ordinary browser, 10 bridge browser, 153 pgTAP. All mandatory steps passed. Keep production switch default-off.

### M02 Scoped usage

- Status: Integrated, PR #71 merged by verified non-forced fast-forward.
- Current candidate: 64b517b175b626b03c1826a73f8141f9618048fe. Prior combined database run 47632334342 passed all 183 pgTAP assertions, Auth/RLS, quota lifecycle and generated parity. Formatting recovered from pinned CI; corrected separately rendered settlement/cost labels after ARM64 unit failure. Fresh runs: Python 47632973266, Application 47632973283, Database 47632973274, Runner 47632973256.
- Branch: feat/polyglot-scoped-usage, PR #71. Parent 27764d5c7c062612c41ffbb60a42264b5e14406b passed four workflows; 183 pgTAP assertions verified in 47629187156.
- Preserve both accepted #66 and #71 histories. Reuse exact migration and generated database-type blobs; add caller-token BFF, strict shared contract, dashboard card, mock-route and browser assertions, disposable usage API checks.
- Accepted evidence: all four workflows 47632973266, 47632973283, 47632973274, 47632973256 passed. 600 Python tests, 296 web unit tests plus 16 dedicated provider HTTP, 26 ordinary and 10 bridge browser tests, 183 pgTAP. Default-off flags retained.

### M03 Durable provider health

- Dependencies: #69; M01/M02 integration.
- Status: Integrated via #79; all four exact-head gates passed. Python 714, web 309 + 16 provider HTTP, browser 36, pgTAP 279. Runs 47633704759, 47633704738, 47633704725, 47633704739. Independent #72 newer Gemini work at 8420781c2319d8e505a26d5b534a86d639807c7f preserved for review; not part of accepted exact head.
- Candidate: Reuse #73 feat/polyglot-durable-provider-health, d834a365cda70f89be7b1abf35a7cd9fb33eacc4; original #70 preserved; related #72.
- Next action: Existing #73 includes permanent migration and packaging. Verify Application CI, exact blob reuse, routing and conflicts; reconcile with #66 and #71. Do not duplicate.

### M04 Model Hub

- Status: Integrated read-only vertical slice, #77 at ccb0afa4c88276dd0a5f210e55b80a0a775011c9.
- Private Python list/detail, caller JWT registry, filters, pagination, frontend, disposable HTTP and browser acceptance. Combined worker head 8b05d9da7fd63f26e2ad74634386a1bed828bd59 passed all four workflows 47637453481, 47637453475, 47637453451, 47637453446.
- Phase 07 still requires favorites, recent views, custom configurations/endpoints with SSRF controls and pricing provenance. Never enable execution without authorization.

### M05 Chat and comparison

- Status: Integrated offline vertical slice, #76 at 12fac75240c29add98c5bfe7d617c00b6a00da1a, non-forced fast-forward from 8b05d9da7fd63f26e2ad74634386a1bed828bd59.
- Exact-head runs: Python 47637492365, Application 47637492367, Database 47637492316, Runner 47637492398. All passed: 740 Python, 340 pgTAP, 321 main web + 16 provider HTTP, 27 ordinary + 12 Python browser tests.
- Source: offline_api.py, offline_handlers.py, offline_contracts.py, model_comparison.py, offline-workspace.tsx, python-offline.ts, packages/contracts/src/offline.ts, permanent offline conversation migration.
- Durable queue admission, idempotency, fenced deltas, context, regeneration, independent lane cancellation, history and tenant denial verified. Production synthetic fallback remains forbidden.
- Full Phase 08–09 still requires folders/search/pin/archive, rename/delete/edit/branch, attachments, rendering/export/sharing, retrieval/tools, comparison metrics/ratings/advisory/synthesis.

### M06 Agent runtime

- Status: Published synthetic vertical candidate on #74, built on accepted #75 with original plan history.
- First head 09fe2aaca9d844b0d2214f910a3d5ea69a83da91: immutable versioned definitions, caller authorization, durable runs, validated sequential DAG, shared fenced worker, synthetic byte budgets, deadline, cancellation, private API, strict contracts, BFF and Agent Studio history. No real provider calls or tools.
- Python 47651881550 passed 756 tests plus 34 subtests; only strict generated OpenAPI equality failed. DB 47651881585 passed 382 pgTAP, all actual mixed worker and tenant isolation tests including new versioned agent execution, then failed only generated type parity. App 47651881670 failed format gates; runner 47651881611 passed.
- Recover actual migration and generated contracts, verify all four exact-head gates; then integrate only a non-divergent accepted candidate. Tools/approval and retrieval context, general model-selected task orchestration and production requirements remain incomplete.

### M07 Tools and approvals

- Dependencies: M06.
- Status: Pending.
- Candidate: Reuse runtime.
- Next action: Versioned schemas, exact-action approval binding, atomic consumption, controlled test tools.

### M08 Workers/recovery

- Status: Integrated durable foundation #80 at 8b05d9da7fd63f26e2ad74634386a1bed828bd59. Exact gates 47637453481, 47637453475, 47637453451, 47637453446 passed. Chat/comparison uses the worker at accepted #76.
- Source: durable_worker.py, worker_integration_check.py, 20261206095212_durable_workers.sql. Actual competing workers, lease/fence recovery, cancellation, retry and ambiguous-effect barrier verified.
- Other domain handlers, production scheduling, agent/workflow orchestration and full operational acceptance remain outstanding.

### M09 Knowledge/memory

- Status: Integrated verified offline knowledge slice, #75 at eaba01c51f1160af0790e2350b6b4c30e750b73f. Preserves accepted branding and Chat/Compare ancestry.
- Exact-head Python 47650594678, database 47650594907, application 47650594674 and runner 47650594682 passed, including mandatory steps. Unchanged browser job rerun passed after a navigation timeout; no assertions changed.
- Actual results: 747 Python, 321 main web, 16 provider HTTP, 28 ordinary and 13 bridge browser tests, 368 pgTAP. Actual authenticated knowledge queue, fenced embeddings and provenance, private memory, isolation, mixed-workload execution and stale-fence recovery passed. Permanent generated migration, OpenAPI and types verified.
- Remaining: expanded formats/collections, hybrid retrieval, authorized Chat and agent context, retention purge and approved memory scopes. No live embedding calls or production worker activation.

### M10 Multi-agent/workflows

- Dependencies: M06-M09.
- Status: Pending.
- Candidate: Reuse agent and worker runtime.
- Next action: Bounded delegation, shared budgets, validated DAGs, approval/recovery, application integration.

### M11 Final acceptance

- Dependencies: M01-M10.
- Status: Pending.
- Candidate: PR #49; existing migration docs.
- Next action: Full security, performance, regression, exact-head verification, rollback, owner review.

## Evidence

- M01 prior head: Python [47626285724](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626285724), Application [47626285662](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626285662), Database [47626285659](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626285659), Runner [47626285739](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626285739) report success. Application mandatory authenticated browser, bridge and provider HTTP steps report success. Both branch histories diverge from 1f4337719421e2a47296b8d30f18aca1ff175544. Only Dockerfile and .dockerignore overlap. Preserve exact other #66 blobs and all #69 files. The combined candidate requires fresh CI.
- M02 prior head: Python [47628132912](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47628132912), Application [47628132831](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47628132831), Database [47628132855](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47628132855), Runner [47628132851](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47628132851) report success. Database generated scoped usage artifact ID 15978706994 and generated types artifact ID 15978826303; staged migration is not permanent and UI remains outstanding.
- M03 Python [47626472731](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626472731) failed Docker COPY because provider_health.py was excluded from build context. The current allowlist also omits provider_retry.py, provider_routing.py and provider_health_store.py. Python unit, Ruff, compile and audit steps passed; Runner [47626472836](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626472836) passed.

## Reconciliation ownership

- Usage: #71 caller-authorized reporting projection and Python API are canonical. Preserve #72 public web path and verified-user pattern, not its competing service-role summary. Consolidate the older four-argument service-role SQL reporting signature and tests before the combined gateway is accepted.
- Durable health: #72 and #73 use identical permanent health migration blob 3ee2c2378958b98e64fea16d06e437c1176a5a8d and adapter blob f56dfc9db8a273167fb798cf826b5c39ff75e928. Retain the additional conflict/read-back behavior from #73 after source review; one migration only.
- Gateway, Vault, metadata persistence: reuse #72 at 4aa5da3ac98e3feb1c5972fa1f9027cb6b3eb3f8, including scoped quota and bounded recovery. Preserve original branch history. Do not activate credentials or workers.
- Catalog: #72 model hub domain and registry snapshot contracts; #77/#50 frontend/navigation. Add real private query routes, caller authorization and narrowly scoped trusted metadata-only access, not broad service-role credentials.
- Shared generated database types: retain the #72 candidate blob temporarily for its new RPC clients. It is not combined generated parity. Recover the exact full-schema artifact from disposable CI and commit before acceptance.
- Docker and CI: union explicit module allowlists and mandatory verification, preserving runner isolation and no-force branch updates.

## Resume

First verify latest #75 exact-head runs, recover pinned OpenAPI/ledger formatting and combined generated database types; remove temporary formatter recovery; preserve all tests. Reconcile Develop branding using a separate migration-owned candidate with both histories; then reconcile with the accepted knowledge head. Continue Phase 07–21 vertical slices and final acceptance. Do not claim unexecuted checks.

### Combined gateway preparation

The next candidate joins #71 at 64b517b175b626b03c1826a73f8141f9618048fe, #72 at 4aa5da3ac98e3feb1c5972fa1f9027cb6b3eb3f8 and #73 at d834a365cda70f89be7b1abf35a7cd9fb33eacc4. One health migration and one scoped usage projection are retained. The old four-argument service-role usage routine is excluded from the unreleased gateway migration; its authorization tests are ported to the canonical caller JWT RPC. Preserve the existing scoped quota and recovery tests. Full schema replay, type artifact recovery, browser and all four exact-head checks remain mandatory. Do not advance PR #49 ahead of the usage acceptance gate. Recheck intervening #72 changes before accepting the reconciled candidate.

### Reconciled gateway verification checkpoint

PR #79 contains the three-parent reconciliation. Database run 47633204283 passed 279 pgTAP assertions, migration replay, lint, Auth/RLS, concurrent quota, health CAS/restart, and generated app typecheck; its checked-in parity comparison failed as expected on the provisional blob. Exact CI-generated artifact 15980482449 was recovered; SHA-256 3c4db597a4c2f4b5ff6a351b1ae470fa830765bd0e4e8fbd54e12817f835b22a, Git blob 0c3ef55ee594f27cbe90cb67cd8f448938d40da8. Formatting artifact 15980841007 (run 47633419775) yielded exact OpenAPI blob d0027fe11668d25d5ff4afc54f9ffe5eb9c81020 and recovery route blob c7046a8e40bdbe04d053b53a62e7a4e45d73257e. Temporary formatter recovery steps removed; mandatory gates unchanged. The intervening #72 head bf3337366de5b5425bf4873391352e05ee1ad0fc incorporates #66; its organization activity files were already preserved, with overlapping env, Docker, OpenAPI, dashboard, tests and ledger reconciled through #71. Preserve its ancestry. Verify the newest #79 exact head, all four workflow conclusions and mandatory test steps. If green and central still at 64b517b175b626b03c1826a73f8141f9618048fe, fast-forward non-forced, then implement #77 actual caller-authorized snapshot query routes and BFF/UI using the established model_hub domain. Do not claim live or production acceptance.

### Model Hub resume

The accepted gateway is 41589498d9108c9db9e6b03cf1831e3dbe6e8f28. PR #77 now stacks on it while retaining the preview history. Complete permanent artifacts and fresh CI before fast-forward. The new registry reader is metadata-only. Independent #72 additional Gemini changes remain preserved but unaccepted. Durable worker foundation is the next dependency for Chat, Agent Studio, approvals and workflows.

### Model Hub generated artifacts

First candidate 95a6e35baf3c7f4fa036baa2b84cc728a382773a: Python 717 passed with only checked-in OpenAPI mismatch (47634664646); DB 293 pgTAP, actual loopback list/detail/authorization/capability checks passed (47634664578), but app typecheck failed on a relative fixture import. Corrected import; exact CLI-generated migration 20261206094423_model_hub_reader.sql (blob bc256f824d9f65e6b3a06e7e57cdc6a83778b78e) and generated DB types blob 12f8614d8d60ce09694e076c8adae8d13b997a5e committed. Retired temporary migration and schema generation steps. The OpenAPI reconstruction matches all generated path and schema digests; final formatting and exact-head contract test required. Recovered pinned Prettier blobs from ARM64 output, preserving assertions. No real provider calls. Next: inspect new exact-head CI and repair only actual failures.

### Combined Model Hub and worker foundation

Worker candidate #80 at 207f142c781643afe6c464f461b7ce9a9f477fa2 contains the permanent CLI-generated durable worker migration and exact generated types. Database 47635344207 passed all 307 pgTAP assertions and real competing workers, concurrent idempotency, lease expiry, restart fencing, cancellation, bounded retry and effect reconciliation. Its only failure was generated parity, now corrected. This tree preserves #77 ff99c442c4d3de141922086970594e8f04f0d073 ancestry, both migrations, both disposable integration checks, and unioned generated signatures provisionally; combined generated parity and all four CI gates must verify. Domain integration remains pending.

### Chat and Compare candidate extension

PR #76 preserves its original comparison implementation and now stacks on the combined worker/Hub candidate, plus the Hub provider accessible-name correction ccb0afa4c88276dd0a5f210e55b80a0a775011c9. Source includes owned conversations, idempotent submission, durable streaming deltas and results, context assembly, regeneration, individual comparison cancellation, private API, strict contracts, authenticated BFF/SSE, UI and real disposable journey tests. Offline fixture mode is deliberately restricted to GitHub-hosted loopback acceptance; no production execution. Staged migration, OpenAPI and formatting artifact recovery are branch-only until committed permanently. No integration claimed. Next: recover artifacts and verify all exact-head gates; reconcile accepted Hub/worker ancestors before accepting.

### Chat/compare verification repair

- Candidate `c601d2132de5d7f0d556d082df0b7051295b6662`: disposable database schema lint and all pgTAP passed; actual earlier integration checks passed. Offline Python integration stopped on missing `UUID` import; Python Ruff identified the same issue. Application formatting failed. Runner verification passed. No acceptance claimed.
- Restored UUID import, recovered exact pinned formatter blobs, and preserved CLI-generated migration `20261206100316_offline_conversations.sql` (byte-identical to staging). Removed temporary migration/format recovery. OpenAPI generation and type parity still require exact artifacts and rerun.

- `c4d7987e6eb49aa87b3d60a69642ecee9fa984c7`: Ruff and 739 Python tests passed; checked-in OpenAPI parity was the remaining Python failure. Application ARM64 reached unit tests and found the placeholder test missing mocks for its new server-only dependencies. Recovered the generated OpenAPI schemas/routes and retained all placeholder assertions with explicit disabled-flag mocks. Exact-head CI still required.

- Database CI `47636733693`: schema lint and 340 pgTAP assertions passed; private Python integration including offline Chat/Compare completed; checked-in generated database type parity was the remaining failure. Restored the byte-exact generated blob `dd7d48f92c48f0ec420016accf8d42419f9dfd6e` from its CI diff. Rerun all four gates.

### Accepted worker ancestry

Central fast-forwarded to worker head `8b05d9da7fd63f26e2ad74634386a1bed828bd59` after all four gates (Python 47636759254, database 47636759289, application 47636759207, runner 47636759273) passed: 728 Python, 321 web, 321 pgTAP, 38 browser, 16 provider HTTP. Actual competing workers/restart/reconciliation passed. The Chat/Compare candidate already contains the accepted Model Hub repair; reconcile the accepted worker parent, preserving all source and re-run all exact-head checks.

### Knowledge integration candidate

- Accepted Model Hub and worker engine are preserved. Chat/Compare `12fac75240c29add98c5bfe7d617c00b6a00da1a` has passed Python, database and runner; browser gate was still pending at preparation.
- PR #75 stacks on that candidate and preserves the original knowledge domain/migration. Adds fenced atomic embedding/job completion, idempotent bounded document queue, authenticated private API, strict shared contracts, BFF and document/memory UI. Real disposable Python and browser acceptance tests added. Embeddings remain deterministic local fixtures; no external model or provider calls. Staged migration and generated OpenAPI/types must be recovered from actual CI, followed by exact-head acceptance. Chat/agent retrieval context integration and full production readiness remain open.

### Knowledge combined verification and permanent generated parity

Candidate `267f2023077dc9fcfd6a9cdab4954770154a3bb3`: Python CI 47649617111 passed (including strict generated OpenAPI equality), runner 47649617103 passed. Database 47649617112 passed all 368 pgTAP assertions, schema lint, real authenticated Chat/Compare, competing workers, mixed Chat and knowledge ingest, recovery fencing and generated application typecheck. Only checked-in generated type parity failed. Exact artifact 15987931984 was recovered (SHA-256 `f6d1c909de98ab2c7de4c65122a6fa115bd6f7f3c648567a44ed8e989b579447`, Git blob `901303cd4084bb380abc69b25321b239a3aff1f8`). Application 47649617115 reported only generated OpenAPI formatting at its format gate; recovered pinned Prettier output `014719b466f1a21d6f736f74796c3c5ac279db60`. Temporary formatting recovery retired. Rerun all four exact-head gates, including actual browser journeys. Independent branding reconciliation #81 preserves Develop `c7127375db1b47d723c8cad25d9390b2d46ccc2b` and accepted #76 ancestry; candidate `beebbf3d06cafff51a83005443bf490efa78030f`. Integrate only green exact heads, then reconcile remaining candidate ancestry with fresh combined checks.

### Accepted branding ancestry and next Phase 07 candidate

PR #81 accepted at `beebbf3d06cafff51a83005443bf490efa78030f` after exact Python 47649770161, database 47649770218, application 47649770100 and runner 47649770212 passed all mandatory steps. Preserved Develop `c7127375db1b47d723c8cad25d9390b2d46ccc2b` and prior migration ancestry without changing Develop. All 23 branding paths are disjoint from the 33 knowledge candidate paths. This merge preserves the original knowledge candidate `a7b314358bd6a23dd8865fedd77648cab15b6392` and exact branding blobs, then requires fresh four-gate verification. PR #82, `579f3d2d2634cb8981a634ce5ec85ad39e27d2c3`, adds account-scoped favorites/recent views, private SQL/API/BFF and UI with two-account and browser tests. Recover its actual generated artifacts and pinned formatting, retire temporary recovery, verify and reconcile with accepted ancestry; no provider execution or custom endpoint activation. Remaining Phase 07–21 gaps are still open.

### Accepted knowledge and Agent Studio checkpoint

Accepted central is `eaba01c51f1160af0790e2350b6b4c30e750b73f`, tree `1dbecc267e8cf067f5ce3442d2d60e6ee4c95b5e`. #75 closed/merged by non-forced fast-forward. Develop remains `c7127375db1b47d723c8cad25d9390b2d46ccc2b`. #49 remains draft. Exact acceptance runs: Python 47650594678, database 47650594907, application 47650594674, runner 47650594682. 747 Python, 321 main web, 16 provider HTTP, 41 browser, 368 pgTAP.

#82 Phase 07 preferences candidate `01ab38134aac1ba5050c5ba48d5ff2d99904c9ae` has permanent CLI-generated migration and exact pinned OpenAPI and database type artifacts, no temporary recovery. Python 47651622396, database 47651622341, runner 47651622383 passed; application 47651622334 still running at checkpoint. Reconcile its actual changed files with accepted #75 and any accepted #74, preserving both histories. Rebuild exact combined generated contracts and rerun all four gates before integration. Custom configurations/endpoints, SSRF and pricing provenance remain open.

#74 first vertical candidate `09fe2aaca9d844b0d2214f910a3d5ea69a83da91` passed actual versioned agent execution, budgets, fencing, cancellation and tenant isolation with all 382 pgTAP assertions. Recovered exact generated migration artifact 15988273399 (SHA-256 `3b4e4990f56fc43579b163c40ba917ed78b7d8f9f177a0e2585025fa9732ffe0`), permanent `20261206125456_offline_agent_runtime.sql` blob `4accaf942fec3399c2b4944907ced90de6e78a7a`. Recovered generated DB types artifact 15988184912 (SHA-256 `44d5cdc5b572e470c8e6d3c9ea1963bfc0be0a83701a3f171424fa96822b8644`) exact blob `5f36ac403a6188507fb1d685433c822125c73972`. OpenAPI artifact 15987829235 (SHA-256 `9d662df95f068a81389e467e5fcc930e0f0ee2bc05a05097e9596af914893380`) entire canonical JSON digest matched Git blob `b6da8edd583a3f61b4d6bca37fef635626504b81`. Pinned ARM64 formatter output recovered for all five changed TS paths. Retire temporary migration/schema generation and staged SQL; next formatting gate recovers pinned OpenAPI output, retire final temporary formatter, re-run all exact gates. Do not claim acceptance before passing Application CI.

Resume next with candidate acceptance and reconciliation, then controlled tool registry and durable exact-action approvals, bounded multi-agent/workflows, and remaining Phase 07–21 scope. No production release gates satisfied.

### Final candidate verification checkpoint

Accepted central remains `eaba01c51f1160af0790e2350b6b4c30e750b73f`. Agent candidate `fadf07797034d58b8babf816ac41db9828876027` passed exact Python 47652354804, database 47652354761 and runner 47652354732. Application 47652354743 stopped at OpenAPI formatting only. Recovered its exact pinned Prettier blob `6b8a880bfc9760f8e988db1fbd958da9d79faff3` from the verified runner diff and retired temporary recovery. Reused configured-public-origin guard and negative tests from preferences to protect Agent Studio writes against internal Next URL normalization; JSON-only requests remain required. These changes need fresh exact-head verification, including browser execution. #82's prior browser gate failed recording a recent view. Published fail-closed configured-origin repair at `915c85280d204111118a6c10ad0e23d7fcc499b7`; hypothesis not yet verified. #82 still needs ancestry reconciliation: retain both parent histories and combine its API routes, application workflow, OpenAPI schemas and database type entries with the accepted central, preserving all other paths and strict generated parity. No integration until green combined checks. Full Phase 07–21 scope remains unfinished.

### Combined implementation candidate (2026-12-07)

Current accepted base `41ba34ad168af25ce5cd72266b3824c2eca6bd34` includes PR #83; exact-head Python 47723920831, Application 47723920600, Database 47723920634 and Runner 47723920677 all passed. The combined candidate reconciles #72 Gemini BYOK, #74 offline Agent Studio, #82 account preferences and #84 tracking. Source branches and accepted SQL migrations are preserved. Gemini SQL changes are appended as a forward migration rather than rewriting the previously accepted gateway migration. Generated OpenAPI/DB types are combined candidates and require fresh actual parity verification. No production execution, hosted change or automatic integration. See the completion checklist for current scope and blockers.

### Initial Go gateway slice

The local-only read gateway in `services/api-gateway` uses the Python core as the caller authorization authority. Go 1.23.2 local vet, five race-enabled tests and build passed, with exact source/test Git blob parity. Added separate Go CI. It is not an active production gateway; gRPC dependencies were blocked by DNS and real core parity is pending. No sprint completion implied.

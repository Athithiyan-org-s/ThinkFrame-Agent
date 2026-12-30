# Migration 66000 identity reconciliation

## Source baseline and evidence

Baseline: PR #90, branch `feat/thinkframe-autonomous-integration`, actual remote head `960883022114dea4dbf22bb9ff9667cf1b82371d` (2026-12-15). This is 96 commits ahead of `bf280224b434f05db0568f661a42fd1647701acb` and 64 commits ahead of `e82383acc7eaaba6ed1a12d354d519f2846a06b9`. PR #92 is closed and merged at `7b135f82a11b66df4db2aa5b91ea18ebf68cac0e`; preserve its migration staging and repair work.

Two distinct implementations have the historical version `20261214066000`:

| Source | Original Git blob | Dependencies |
| --- | --- | --- |
| `20261214066000_graph_media_nodes.sql` | `a6077c874408bfb8053f8fb7f4a29bd499733b0a` | Existing graph, neural media and provenance contracts through 65100 |
| `20261214066000_gemini_credential_verification.sql` | `cc5eac2b6037067887adce0dbd8c8312468af42f` | Existing Gemini owner connection, Vault binding, account and dedicated BYOK writer role |

The credential migration was introduced by `e82383a`; its source record is prepared-only. On 2026-12-15, the connected Supabase project **AI Agent Project** reported `ACTIVE_HEALTHY`. A read-only `list_migrations` request returned the following complete 16-entry history. Neither `20261214066000` nor `20261215000100` appears in either the recorded version or migration name fields.

| Recorded version | Migration name |
| --- | --- |
| `20261128090539` | `20261128000100_workspace_security_foundation` |
| `20261128090547` | `20261128000200_invitation_expiry_and_privilege_grants` |
| `20261128090551` | `20261128000300_storage_viewer_permissions` |
| `20261128090615` | `20261128000500_harden_rls_auto_enable_function` |
| `20261128090717` | `20261128000600_least_privilege_table_grants_and_org_policy` |
| `20261128091046` | `20261128000700_audit_events_foundation` |
| `20261128091323` | `20261128000800_preserve_audit_history_on_workspace_delete` |
| `20261128093019` | `20261128000400_auth_workspace_provisioning_audit` |
| `20261128093220` | `20261128000900_invitation_resend_and_rejection` |
| `20261128093521` | `20261128001000_workspace_settings_rpc` |
| `20261128094131` | `20261128001100_organization_rpc_invoker_security` |
| `20261128094808` | `20261128001200_allow_secure_invitation_token_rotation` |
| `20261128095232` | `20261128001300_fix_invitation_rejection_and_org_rpc` |
| `20261128100327` | `20261128001400_secure_invitation_rpcs_and_durable_expiry` |
| `20261202160427` | `deepseek_vault_secret` |
| `20261202162929` | `deepseek_vault_case_insensitive_lookup` |

This proves that both 66000 implementations are pending for this connected hosted target. It does **not** establish the history of a local Supabase instance, another database, or unrecorded manual SQL. The repository execution environment has no authenticated local checkout or local database history. The Supabase list operation was read-only; no schema, data or migration history was changed.

**Do not blindly rename either historical source.** Both original files and all SQL remain unchanged. The target-specific offline staging map is deterministic for the connected hosted project: retain `20261214066000_graph_media_nodes.sql` at 66000 and stage `20261214066000_gemini_credential_verification.sql` unchanged at reserved `20261215000100_gemini_credential_verification.sql`. This is the mapping already encoded by `scripts/stage_migrations.py` when complete history shows no 66000 entry. The newer `20261215000200_graph_operation_admission.sql` and `20261215000300_graph_dispatch_projection.sql` remain after 15000100 in dependency order.

For any other target, especially a local database, preserve the original evidence and use its own complete, current history snapshot. If 66000 is present, the source blob identity must independently establish which implementation was applied. If that cannot be established, do not stage either identity as canonical; preserve both originals and request the target's migration evidence. No repository-wide filename rename or applied-history rewrite is authorized by the hosted target's evidence. Direct replay from the unresolved original directory is not authorized by this record.

## Offline preparation contract

`scripts/stage_migrations.py` performs no database or network operations. It does not apply SQL, repair database history, reset a database, or activate a service. The commands below describe the future operator preparation interface; they were not run during this implementation.

For an independently established empty first-replay target:

```sh
python scripts/stage_migrations.py /path/outside/checkout/staged --empty-database
```

For an existing target with current, complete authorized history evidence:

```sh
python scripts/stage_migrations.py /path/outside/checkout/staged --history /private/path/history.json
```

The modes are mutually exclusive. Without either mode, the known duplicate causes preparation to fail before creating the destination. Unknown collisions, changed collision SQL, occupied output versions, contradictory history and stale evidence also fail closed. No existing destination is overwritten.

The history document uses this shape. Replace the example values with actual evidence; the example is not a history attestation:

```json
{
  "schema": "thinkframe.migration-history.v1",
  "target": "operator-owned target label",
  "observed_at": "CURRENT_UTC_TIMESTAMP_WITH_TIMEZONE",
  "complete": true,
  "migrations": [
    {
      "version": "20261214066000",
      "name": "ORIGINAL_RECORDED_MIGRATION_NAME",
      "source_git_blob_sha": "INDEPENDENTLY_ESTABLISHED_ORIGINAL_SQL_BLOB"
    }
  ]
}
```

The snapshot must include all recorded versions, not only the collision row, and be no more than 24 hours old. For an applied collision, a filename alone does not prove which SQL ran: establish the original source identity from retained deployment evidence or the authorized recorded SQL. Do not manufacture a blob hash merely to satisfy the input schema. The tool checks consistency; it does not independently authenticate the operator's history export.

## Identity mapping

For a declared empty target, or complete history showing no 66000 entry, the offline copy retains graph media at `20261214066000` and stages the credential SQL unchanged at `20261215000100_gemini_credential_verification.sql`.

For a history-proven applied 66000 identity, that implementation keeps its version and SQL. The other, pending implementation is staged unchanged at the reserved unused output version `20261215000100`, using its own suffix. An already recorded forward identity must match the same source. A pending remap cannot be inserted behind a newer applied version without separate reconciliation.

`20261215000100` is reserved for this target-specific staging mapping; do not add an unrelated source migration at that identifier. Dependent forward migrations must follow both implementations in the selected staged inventory. No shared-history rewrite or migration-history repair command is part of this workflow.

The generated `MIGRATION_SOURCE_MANIFEST.json` records each original filename, staged filename, original Git blob, any historical repair source, staged Git blob and raw SHA-256. The historical 28000/29000 repair mechanism and the 40000/42000 forward repairs are retained. An already recorded original is not replaced during staging. A `PREPARATION_INCOMPLETE` sentinel remains if file preparation is interrupted; do not use such a directory.

## Status

Source: both SQL implementations preserved; history-aware offline collision preparation implemented; source blob identities independently re-confirmed at the current PR #90 head. Connected hosted target: 66000 absent from the complete read-only migration listing; target-specific staging mapping is unambiguous and reserved output 15000100 is unused. Local/other target histories: unavailable, so no global rename is safe. The offline staging command was not run because no repository checkout is mounted in this execution environment. Runtime/migration acceptance: not run. No migration was applied. External activation and deployment remain separately gated.

No tests, builds, formatting, lint, type checks, migration replay, manual CI inspection, hosted migrations, production changes or paid operations were performed.

## Source continuation and execution environment · 2026-12-15

The preceding availability statements describe their historical session. A Git checkout is available in this continuation, and remote source delivery has been confirmed through05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da. No local/hosted database history was queried in this continuation, and the older hosted history above is not a new target attestation. Neither staging nor replay was run under the owner's implementation-only policy.

The offline utility now recognizes two additional exact historical source identities. For an unapplied `20261214061000_specialist_prompt_dispatch.sql` with original blob `2ebc3a5caedd4c1a1afd8d7502b96808a28475a0`, it changes only the malformed `read_local_prompt_budget` dollar delimiters in the staged copy and records the named source repair. For an unapplied `20261214062000_gemini_token_count_evidence.sql` with original blob `324155125b6fc4743f361f34cb4b9e63eb7e2fdf`, it stages the complete idempotent15000700 count-contract repair. Already recorded originals are not replaced. Both original files and both66000 implementations remain unchanged.

Reserved15000100 continues to be solely the history-selected66000 remap. Forward migrations15000200–15001200 retain distinct source identities and dependencies. See [the operation/resource contract](GRAPH_AUTHORIZATION_AND_RESOURCES.md#prepared-migration-dependency-order) for the new prepared scripts. This record does not authorize application, history repair, a global rename or production changes.


## Prepared forward inventory through017 · 2026-12-15

The distinct subsequent source identities are15001300 workspace execution entitlements,15001400 long-form media chunks,15001500 private graph observability,15001600 marketplace governance and15001700 bounded video intervals. They depend on the preserved earlier operation/grant/revision/resource contracts;017 reuses014 chunk storage and013 admission restrictions. These files are prepared source, not applied target history. Reserved15000100 and both original66000 identities remain untouched.018–020 working continuations are separate later versions. No staging command, migration replay or database history query was run.


Prepared15001800 adds entitlement-aware compute/adaptation/video capability projection after013 and017. It does not rename or rewrite any earlier SQL, reserved15000100 or either66000 source.019–022 are independent subsequent working units; no target history or migration execution is asserted.


Prepared15001900 extends the existing connector/credential/synchronization/audit contracts after018 and013 policy definitions. No historical identifier or SQL is rewritten. The forward script is source only; no database history, staging or migration application was performed.020–022 continue separately.


Prepared15002000 extends the existing15001500 service-only observer with retained older unsettled graph coverage, exact selection counts and a partial local-reservation index. It depends on the preserved graph/admission/reservation contracts through019. No prior migration, either66000 implementation or reserved15000100 identity is changed.021/022 remain separate working units. No staging, replay, target-history query or database application occurred.


Prepared15002100 extends010 caption revisions, existing006/014/017 neural receipts and the013 media restriction with exact reviewed generation adoption, immutable request history, deletion-aware copied tracks and root storage-byte enforcement. The existing014 resource projection is extended without duplicating caption records. All historical SQL, both66000 implementations and reserved15000100 remain unchanged.022/023 are separately assigned subsequent source versions. No staging, replay, target-history query or migration application occurred.


Prepared15002200 integrates independently registered training with the existing durable job kind, current workspace/role/entitlement policy, compute allocation intervals, exact dispatch preparation and fenced private receipts. It depends on the preserved012/013/018/020 contracts and existing durable queue/compute ledgers. Neither66000 original, reserved15000100 nor any earlier SQL is changed.023 is separately assigned to internal invoice adjustments;024 is reserved for knowledge continuation only if required after source reconciliation. No staging, replay, target history query or migration application occurred.


Prepared15002300 extends the existing internal billing records after013 entitlements and the006 canonical JSON digest helper. It adds immutable invoice/source protection, append-only adjustment/reversal events, exact review-bound lifecycle actions and complete bounded administrative/invoice reads. Existing snapshots and event history remain preserved; missing old approval evidence is not synthesized. Neither66000 original, reserved15000100 nor any earlier migration is changed.024 remains a distinct subsequent knowledge source unit. No staging, replay, target-history query or database application occurred.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

Tracked migration inventory at Unit 100: 222 SQL files; both original 20261214066000 files and reserved staging identity 20261215000100 unchanged. Existing 20261216000700 governance audit, 20261216000900 synthesis lineage, and 02800/02900/03000/03100 units preserved. New identities were selected after inspecting the full tracked inventory:
- `supabase/migrations/20261216003200_neural_checkpoint_receipts.sql`
- `supabase/migrations/20261216003300_neural_delegated_speech_release.sql`
- `supabase/migrations/20261216003400_neural_release_reconciliation.sql`
- `supabase/migrations/20261216003500_neural_execution_projection.sql`
- `supabase/migrations/20261216003600_neural_safe_replacement.sql`
- `supabase/migrations/20261216003700_neural_termination_history.sql`
No staging, applied-history query or replay.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 forward inventory through Unit 137

The Unit 120 inventory of 239 historical SQL files is preserved. Eleven forward source migrations increase the tracked inventory to 250. Units 134–137 append exact local knowledge admission, planning progress, integration with the local token ledger and intake route fencing. Both original 20261214066000 files, reserved 20261215000100 staging identity, and the approved history-aware staging procedure are preserved. No migration has been applied or replayed here.

[Batch 02 checklist and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Unit 146 offline source boundary

The pinned graph media blob contains an interrupted seed predicate and duplicate function tail before the complete media arm. For an unapplied graph media output only, `scripts/stage_migrations.py` retains the complete arm and records `graph-media-interrupted-arm-v1` in the existing manifest. The history-selected output version determines whether the graph media implementation was already recorded. Both historical sources, their original identities, the credential source and the reserved staging slot remain unchanged. No staging or replay was executed.

## Units 138–157 · AAI-02 and AAI-03

Inventory totals 261 tracked SQL files. Append 20261216006600 through 20261216007600 in sequence after 20261216006500. Preserve both historical 20261214066000 sources and reserved 20261215000100. Retain the pinned copy repair and applied-history checks above.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

271 SQL files. Append 20261216007700 through 20261216008600 sequentially after 07600. Preserve both 20261214066000 sources, the 20261215000100 staging reservation and target-specific staging.

[AAI-02 and AAI-03 evidence](BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.

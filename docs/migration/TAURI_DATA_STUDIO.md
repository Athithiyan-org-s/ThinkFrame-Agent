# Retained desktop Data Studio

## Implemented source

The Tauri Studios surface now exposes the existing bounded CSV profile and local
interpretation operation. The previous generic studio prompt remains available
for ordinary drafting; the new explicit data review uses the authoritative
Python profiler through the fixed Rust-owned bridge. It introduces no CSV
statistics implementation, model runtime, importer, exporter or business policy
in TypeScript or Rust.

The user supplies a question and CSV, or explicitly copies the existing local
file draft into the CSV field. The review shows the complete CSV, question,
actor, workspace and output ceiling. Only an explicitly confirmed captured
request is sent. Editing inputs discards the pending review. The private backend
receives the CSV, computes its bounded column profile and passes that aggregate
profile with the question to the existing local intelligence engine. It adds no
raw CSV cells, knowledge retrieval, memory, tool grant or hosted-provider request
to the model context.

Existing backend bounds remain:16,384 UTF-8 bytes of CSV,1–250 data rows,1–12
unique printable headers,40 UTF-8 bytes per header and256 bytes per cell. The
question is bounded to4,000 UTF-8 bytes and the final output to1–512 tokens.
Numeric strings retain their exact decimal representation. Formula-looking cells
and arbitrary text remain inert. The interface displays server-computed counts,
minimum/maximum/mean, local interpretation, incomplete task facts and separately
reported planning/step usage. It does not invent correlations or claim an
unreturned statistic was measured.

The new `dataContext` bridge selector accepts only `request_id`, `prompt`,
`data_csv`, `max_output_tokens` and explicit `consent:true`. Rust constructs the
existing `/v1/local/context-chat` command with `task:data` and the existing125s
transport bound. The authenticated session, fixed backend origin and local-only
native command boundary remain unchanged. `researchContext` keeps its separate
contract. The response wrapper binds the native actor/workspace/request context;
its request ID is transport correlation, not an execution receipt or reusable
grant.

The client checks the profile/result/usage bounds and request identity before
showing output. Hidden views, disposal or changed scope clear private inputs,
reviews and results and reject stale completions. Lost responses remain
unconfirmed; no automatic retry is sent. The user may explicitly append the
returned interpretation to the existing artifact draft, whose normal version
and sharing controls remain authoritative.

## Files and acceptance boundary

- `native/desktop/src/workspace-data.ts`
- `native/desktop/src-tauri/src/session.rs`
- `native/desktop/src/workspace.ts`

No backend, migration, packaging dependency, external provider, new privileged
command or model artifact is added. Source is implemented. Runtime acceptance,
native builds/signing/distribution, actual approved local-model availability,
external activation and production deployment remain pending. No CSV or model
request was executed in this source continuation. No tests, verification builds,
lint/format/type checks, browser/database validation, migration replay, manual
CI operation or service activation was performed.

# Native workspace and organization audit activity

## Implemented source

Tauri, SwiftUI and Jetpack Compose now expose the existing authenticated workspace
and organization activity reads. These are content-free audit events, kept
separate from model-run and graph progress. Python and PostgreSQL remain the
authoritative access and event policy; no new audit service or mutation is added.

Each page uses the current native actor/session and current owner/admin workspace
membership. Organization scope comes from the current workspace's existing
organization identity and either that workspace or the caller's currently
authorized organization workspaces. Membership scope is read again after the
page. Scope changes discard the result. The existing backend flags
`PYTHON_ACTIVITY_READS_ENABLED` and `PYTHON_ORG_ACTIVITY_READS_ENABLED` remain
required for their respective routes.

## Bounded read contract

The native surfaces use only `GET /v1/workspaces`, the fixed workspace activity
route and the fixed organization activity route. No caller-supplied absolute URL,
credential, native command or privileged remote webview access is introduced.
Tauri's `auditActivity` bridge is restricted to the existing local launcher and
Rust-owned session.

Pages contain 25, 50 or 100 events. The exact descending cursor combines the
microsecond timestamp with the event UUID; clients preserve both fields and
reject duplicate, unordered or out-of-scope rows. Organization queries require a
half-open time range of at most 31 days and accept the existing optional event
category prefix. Organization scope is bounded to 100 current owner/admin
workspaces; a broader membership must be narrowed.

The event projection contains only event ID, actor ID, workspace ID, event type
and creation time. It never requests private audit payloads, invitation addresses,
prompts or credentials. These identifiers still make the page private.

## Export and lifecycle

An explicit local JSON export rechecks the authenticated scope and repeats the
displayed exact page query. If scope or rows changed, the refreshed page is shown
and a new explicit export is required. Android rechecks again after its document
chooser. The export states that it is a page, not a complete audit archive. Its
provenance is an authenticated read, not a new server execution receipt.

Loading, empty, disabled/denied and stale-session states are distinct from
successful reads. Native foreground/disposal changes and desktop visibility or
workspace changes discard stale responses. No automatic mutation, grant or
export is inferred from opening the screen.

## Source paths

- `native/desktop/src/audit-activity-contracts.ts`
- `native/desktop/src/workspace-audit-activity.ts`
- `native/desktop/src/workspace.ts`
- `native/desktop/src-tauri/src/session.rs`
- `native/apple/Sources/AuditActivityModels.swift`
- `native/apple/Sources/AuditActivity.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/AuditActivityContracts.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/AuditActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`

No dependency, migration or new native privilege is required. This unit is source
implemented; runtime acceptance, native platform builds/signing/distribution,
external activation and production deployment remain separately pending. No
tests, builds, lint/format/type checks, browser/database validation, migration
replay, manual CI action or operational activation was performed.

## Continuation

The semantic process cancellation and operational backup/recovery units remain
separate source increments. The next media increment extends existing PCM
interval processing through streamed private source spooling and independently
reviewed operation/window contracts. These partial units do not establish broad
Phase 04–21, AAI or technology-stack completion.

### Workspace audit category parity — 2026-12-15

After confirmed head `96b52af6b32e39e4a6999b2883134edbb732ce1b`, extend the existing owner/admin workspace audit read with an optional lowercase event category (one letter followed by up to 31 lowercase letters or digits). Python applies the exact category prefix before bounded pagination and rejects mismatched returned events. The official Next.js activity page and private BFF preserve workspace/category in paging links. Tauri, SwiftUI and Compose use the same category for workspace and organization scopes, confirm returned event prefixes, invalidate changed filters, and retain the existing reviewed export. Existing RLS, current membership checks, fixed native origins, event metadata minimization and pagination remain unchanged. No new audit ledger, producer, migration, privilege or activation. Graph authorization/revision event production and broader audit reconciliation remain open; a filtered read is not proof of complete event coverage. Source only; runtime acceptance pending. No validation or deployment performed.

Changed source: `apps/core-api/workspaces.py`, `apps/core-api/main.py`, `apps/web/src/server/workspaces/python-activity.ts`, `apps/web/src/app/app/activity/page.tsx`, `native/desktop/src-tauri/src/session.rs`, `native/desktop/src/audit-activity-contracts.ts`, `native/desktop/src/workspace-audit-activity.ts`, `native/apple/Sources/AuditActivityModels.swift`, `native/apple/Sources/AuditActivity.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/AuditActivityContracts.kt`, `native/android/app/src/main/java/com/thinkframe/mobile/AuditActivity.kt`.

# Native desktop DOI research intake

The Tauri local launcher now implements the existing Crossref/DataCite research flow inside Studios. It reads current workspace connector configuration, collects one exact DOI, a local question, the permitted answer/analyze specialist and the output ceiling, then presents the complete request for explicit confirmation. It uses the same Python local context-chat and public citation contracts as the retained web/mobile clients.

## Request and privacy boundary

The new `researchContext` resource is a narrow branch of the existing Rust-owned `desktop_request` bridge. The command remains restricted to the local launcher by `local_launcher`; remote webviews receive no additional native capability. Rust revalidates its held session and verified user identity and constructs the one fixed `/v1/local/context-chat` request. The webview cannot supply an upstream origin, request headers, bearer token, private context switches, arbitrary mode or tool. The existing fixed HTTPS transport, redirect rejection and response bounds remain in force.

The bridge accepts a supported DOI, at most4,000 UTF-8 question bytes, one answer/analyze role, either Crossref or DataCite,1–512 maximum output tokens and explicit consent. It fixes the operation to local research with no saved documents or memories. Only the DOI is sent to the fixed metadata provider by the existing Python connector. The question remains in local processing. Provider configuration, workspace entitlements, current membership, registered local availability, exact tokenizer accounting and tool authorization remain backend responsibilities; the desktop does not bypass a managed workspace restriction.

The user reviews a frozen copy of the request. Changing inputs invalidates the review. Submission consumes the local review and clears the DOI input. No automatic retry or hosted fallback is sent. Account/workspace/navigation changes discard stale presentation; the Rust-held identity remains fixed for the in-flight request. The local correlation UUID is not presented as an authenticated execution or provider usage receipt.

## Result and retained activity

The client verifies the response envelope, local model/cost status, bounded result shape and exact tool/role/DOI identity. When a citation is returned, its invocation identity and metadata digest are shown. Bibliographic metadata is not described as research findings. A selected specialist that was not needed produces no citation claim. Partial/truncated local output stays visibly partial/truncated.

The answer can be copied into the existing studio draft or exported with its bibliographic metadata. Saving a project artifact remains an explicit existing library operation. Configuration and recent activity come from the shared connector registry; reading them never contacts a provider. The bounded caller journal is shown with its evidence source and cannot establish that an uncertain request did not run. Integration navigation now opens the native Research Studio directly.

Source files: `native/desktop/src/workspace-research.ts`, `workspace-connectors.ts`, `workspace.ts` and `native/desktop/src-tauri/src/session.rs`. This unit adds no SQL migration, new authorization service or queue.

This closes the concrete missing desktop DOI intake documented by019. Source implementation remains distinct from runtime acceptance, configured connector/model availability, external activation and native signing/distribution. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed. No provider request, deployment or model activation was performed by this source implementation.

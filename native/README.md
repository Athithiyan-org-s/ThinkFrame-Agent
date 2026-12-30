# Native clients (implementation candidate)

The three clients use the existing ThinkFrame application and versioned Python API rather than duplicating business rules. A Windows x64 development executable was cross-built on Linux. Device acceptance, signing and store release remain open.

- Desktop: run `npm ci` in `native/desktop` to install the locked launcher and Tauri CLI. Set THINKFRAME_DESKTOP_WEB_ORIGIN to the approved web origin. An explicit local preview can use http://127.0.0.1:8010 with THINKFRAME_DESKTOP_LOCAL_PREVIEW=true. The bundled launcher also supports independent native API access as described below. External web content has no remote IPC grant, cross-origin navigation or popup permission.
- Apple: use XcodeGen to generate the iOS 17+ project on a Mac, and operator-only Local.xcconfig with approved HTTPS API and Supabase origins and the Supabase publishable key. Keychain stores session tokens. No provider or service-role credentials.
- Android: use JDK 17, Android SDK 35 and Gradle 8.11.1 with the checked Gradle configuration. Supply thinkframeApiOrigin, thinkframeSupabaseOrigin and thinkframeSupabasePublicKey as local Gradle properties. Android Keystore AES-GCM protects session tokens; backup and cleartext are disabled.

Both mobile clients implement email/password sign-in, secure session restore/refresh, sign-out, workspace navigation and optional local text chat. They require a reachable owner-approved HTTPS gateway and the same Supabase project; the existing gateway is loopback-only and is not a public mobile endpoint. Native local chat is opt-in on the gateway and core, not Gemini or a hosted fallback. Full native history, approvals, push, file/voice permissions, offline drafts, accessibility acceptance, dependency lockfiles, platform packaging and signing remain outstanding. Do not publish or distribute unsigned/unverified clients.

Both mobile clients now provide explicit saved-local-chat and team-run submission, refresh, previous-turn continuation, cancellation and confirmed deletion. Existing direct local chat remains available independently. Durable prompts/results are restricted to the configured loopback database on the server; a reachable owner-approved HTTPS gateway is still required for device access. No silent fallback from an uncertain durable submit to direct chat.

### Desktop development build

From `native/desktop`, run `npm ci`, then `npm run build`. The launcher
uses the checked-in PNG and ICO converted from the shared ThinkFrame SVG.
After installing the Windows GNU Rust target and its MinGW toolchain, use
`cargo build --manifest-path src-tauri/Cargo.toml --locked --features tauri/custom-protocol --target x86_64-pc-windows-gnu`.
Keep the generated `WebView2Loader.dll` beside the executable on a
Windows host with the WebView2 runtime. The development executable
embeds the launcher. It does not enable signed updates. Use a configured
API and verified workspace origin for device acceptance.

### Gemini native integration

SwiftUI and Jetpack Compose expose masked owner-only key submission/rotation and confirmed disconnect, caller-scoped Gemini submission with explicit prompt consent, history, cancellation, held-answer status and independently verified answer display. Key text is cleared from the form when submitted; never saved in local session storage. Uncertain submissions retain the same request ID while the screen is open. No automatic replay or local/paid fallback. Use the explicitly approved private HTTPS device gateway and a trusted device certificate. Connection and chat flags default off. Builds, device acceptance and hosted provisioning remain separate.

### Desktop local draft file chooser

The bundled TypeScript launcher now exposes a user-selected system file
chooser for bounded UTF-8 plain text, Markdown and CSV. It checks type, byte
limit and decoding, renders text without HTML interpretation, and supports
local editing, selection and clearing. No path is passed to the Rust bridge;
the draft stays in the launcher's memory, with no automatic clipboard,
network, remote IPC, persistence or workspace transfer. The user decides
whether to copy and paste into a workspace. OS/WebView file-dialog behavior
and packaging remain unverified. Signed updates and secure persistent
settings are not enabled; the approved origin remains operator-configured.

### Native run event transport

SwiftUI and Jetpack Compose now consume authenticated bounded SSE snapshots
from the existing Go/Python local and Gemini run endpoints while a relevant
screen is in the foreground. Each frame is bound to the original run,
workspace, actor and immutable prompt/model parameters. Gemini text and usage
remain subject to the existing verified-release contract. A bounded read-only
reconnect loop follows queued/running jobs and accounting-pending replies;
it never automatically submits or retries a mutation. Stream failure leaves
a manual refresh path. There are no background notification permissions or
push registrations. Native build, device and transport acceptance remain
separate; no manual verification was run.

### Device-only drafts

Both mobile clients now offer one explicitly saved, encrypted local text
draft with a seven-day access limit. The draft is bound to the verified
account, workspace, and configured API/identity origins; a fresh unlock
requires current writable membership. Apple uses a separate
ThisDeviceOnly Keychain item and Android uses a separate Keystore AES-GCM
key and private ciphertext preference. Saving requires confirmation that
the one device slot will be replaced. Explicit sign-out clears the draft.
Editing after unlock does not require a network connection. The system
file chooser grants access only to the selected UTF-8 text, Markdown or
CSV file (32 KiB maximum); the chosen OS document provider may itself
retrieve a cloud-backed file. The application does not upload selected
bytes. An explicit Use action copies a bounded draft into the local chat
form, which requires a separate Send action and server authorization.
There is no automatic Gemini transfer, offline execution, background
sync or attachment ingestion. Native OS behavior remains unverified.

### Desktop secure settings and signed releases

The launcher persists only bounded appearance preferences through the native
Windows Credential Manager, Apple Keychain or Linux Secret Service. There
is no plaintext fallback and no setting that can change the approved web
origin, credentials, or privacy policy. Linux requires its operating-system
Secret Service and build dependencies. These settings are per OS user.

Signed updates are an opt-in Rust Cargo feature (`signed-updates`). Ordinary
and debug builds do not offer update downloads. A release maintainer must
provide a reviewed static HTTPS manifest URL and the exact public signing
key using the build-time `THINKFRAME_UPDATE_MANIFEST` and
`THINKFRAME_UPDATE_PUBLIC_KEY` variables. Use a private release config
derived from `src-tauri/tauri.release.conf.example.json`, set the same public
key, enable signed updater artifacts, use a compatible pinned Rust toolchain
(1.94 or later for the selected plugin) and a Tauri CLI supporting
version-bound signatures. Keep private signing keys outside the repository;
no release keys, server or signing operation are provisioned here.

The native check reads a bounded manifest only on explicit user action.
It accepts a newer release only, does not follow redirects or proxies, and
requires the package URL to be on the approved release origin. Installation
requires a matching fresh offer, confirmation and closed workspace window.
The download is bounded to 256 MiB; the Tauri plugin verifies both the
artifact signature and the signed version before installing. The remote
workspace has no updater or secure-store capability. The release host must
serve the manifest and packages directly over HTTPS. No updates are checked
or installed automatically. Dependency resolution, platform packaging and
signing acceptance remain separate; no build was run.

### Direct native local token streams

The SwiftUI and Jetpack Compose clients now also expose an explicit
unsaved live local chat action using the versioned private HTTPS gateway
stream endpoint. It is separate from saved run updates and the ordinary
single-response local chat action. Native parsers bind each delta to the
submitted request and workspace, enforce byte/frame limits, and require
the complete result and token count to match the received text. The view
cancels on leaving the foreground or explicit cancellation, discards
incomplete output, and never retries a mutation or falls back to a hosted
provider. A blocked socket/GPU operation can take time to unwind; these
source changes are not native device or hardware acceptance.

### Local run alerts (Apple and Android)
Saved local and Gemini run screens now offer explicit, per-screen opt-in to
operating-system local notifications. Permission is requested only by the
user control. An authenticated transition observed in the open foreground
stream produces a generic alert, without workspace, user, run, prompt or
answer data. Gemini accounting-pending snapshots do not trigger a terminal
alert until the terminal update is released. No background watcher, external
push service, permission bypass, or automatic retry is added. Sign-out and
the disable control clear the local notification. OS/device acceptance
remains separate.

### Additional integration surfaces

The launcher offers approved module routes and explicit browser data clearing. Sign out of the server first. The clearing control requires the open workspace window. Keyring preferences are managed separately. The iOS project targets phones and tablets and enables Mac Catalyst. Both mobile clients accept bounded UTF-8 text attachments for review, request comparison of two or three released answers and can send a separately consented prompt to an eligible alternate Gemini model. Keep unknown request IDs for reconciliation. No platform build or signing is recorded here.

Both mobile clients use the configured HTTPS gateway for project tasks, shared artifact reads, delivery reviews and optional document extraction. Office and PDF previews upload at most 32 KiB to the workspace API. Edit the extracted text before adding it to the prompt. Approval of a payload never queues delivery on its own. Only the author may confirm sending after a separate reviewer approves the digest.

Set THINKFRAME_HYBRID_RECOVERY to true in the Apple local configuration or thinkframeHybridRecovery=true in Android Gradle properties to show the optional server-local recovery choice. Server authorization and explicit consent for each eligible new objective are still required. A retained conversation can be removed as a group from the search view when settled and unlinked. Usage and separately saved copies remain.

Knowledge and memory supports private text ingestion, job history, reindex, collection membership, authorized text and vector search, and private expiring memories. The five studios run through the local context API. Research, Coding, Documents and Creative optionally retrieve authorized documents. Data sends bounded CSV to Python for profiling. Model results remain separate from the editable draft until appended. Saving a revision requires the retained version. Share or export explicitly sends text to the system transfer UI. Keep the gateway, local inference, knowledge and library gates aligned with the selected workspace.

Apple and Android projects use the shared library commands for membership, assignments, exact saved version sharing, withdrawal, proposal review and publication. The project revision protects mutations from stale access. Shared copies can outlive withdrawal. Private Gemini context uses a separate composer. Review the complete payload and model before authorization. After an uncertain submission look up its ID or retry only that exact request. The comparison transfer editor sends reviewed excerpts to the local model under separate consent.

Agents and workflows share the version library, installation and publishing policy. Review template JSON in the private editor before saving. Only a saved private version can start a run. Publishing, deletion and scheduling are separate actions. Schedule review accepts the definition fields from the browser schedule command without operation, workspace, consent or identity fields. Both clients generate the request ID and present the proposed schedule before submitting. The server binds the current caller and policy. The optional PNG scan attachment uses the same bounded converter as the web interface.

Research Studio can request one bibliographic record by public DOI on an operator-enabled workspace. Clear saved-document selection, review the exact identifier and grant the answer role one lookup. Only bibliographic metadata is returned.

### Optional Research Studio and administration

Use THINKFRAME_ORCID = true in Apple Local.xcconfig or thinkframeOrcid=true in Android Gradle properties only for deployments with the [researcher broker](../docs/migration/INTEGRATION_IMPLEMENTATION.md#orcid-activation). Configure THINKFRAME_BROWSER_ORIGIN or thinkframeBrowserOrigin for the approved HTTPS web origin. The browser completes OAuth in the selected workspace. No OAuth code or provider token is passed to a native app. Refresh the identity in Research Studio to request public DOIs and review a separate Crossref grant.

The same browser origin supports registration and password recovery. Apple and Android also support encrypted .tfc transcripts, private storage transfers and speech jobs. Owner reporting controls are gated by the shared policy and statement services. Prices are in minor currency units. Estimates always have zero due. Platform builds and runtime acceptance are pending.

### Workflow and Knowledge controls

In Templates, open a private workflow version and select Schedule this version. Review the copied plan, trigger and local objective before authorizing it. Schedules shows retained run pages and offers separate future-only revocation and schedule-wide halt. Team runs can authorize a one-time sandbox inspection when durable grants are enabled. File extraction in Knowledge and Chat sends the original to the configured workspace API for preview. Queueing private ingestion or sending prompt text to Gemini is a separate decision. PDF and PNG conversion require their respective server profiles.

The private editor can capture a nearby frame from a locally decodable MP4 or Android WebM. Frame extraction uses device APIs and the private upload action creates a new item. Install compatible Python readers and the comparable route and capacity timeline migrations before releasing clients with those controls. Hosted structured plans require a new review for every call.

## Desktop native workspace

Set `THINKFRAME_DESKTOP_SUPABASE_ORIGIN`, `THINKFRAME_DESKTOP_SUPABASE_PUBLISHABLE_KEY` and `THINKFRAME_DESKTOP_API_ORIGIN` in the trusted launcher environment. Use approved HTTPS origins without a path and a public `sb_publishable_` key. Local browser preview settings do not enable cleartext authentication. Use the same Supabase project as the authenticated API. Desktop and embedded web sessions are independent. Sign out of each separately.

The Rust bridge limits API requests to fixed services, rejects redirects, checks current identity and keeps bearer credentials outside the JavaScript response. Optional session restore uses one rotating refresh token per configured pair of origins in the platform credential store. A fresh password sign-in is required after an interrupted rotation. Always check the logout notice for keyring or server revocation failures. Native run notifications poll only while the application is open, stop on workspace changes and report no private content to the desktop shell.

The native launcher handles local objectives, private text import, approvals, history, cancellation, neural jobs, studio saves, workflow plans and schedule changes. The workspace webview remains available for browser-based OAuth, registration, profile management, advanced editing and other shared surfaces. It has no access to launcher credentials. Review downloaded exports as independent private copies. Packaging, signing and platform acceptance remain separate.

The desktop launcher streams activity through authenticated Rust IPC. It supports hosted objective advancement, separate child approvals, conversation organization, comparison of released answers and model-specific retries. Desktop, Apple and Android clients also support workspace membership management and review the exact serialized Gemini turn before sending. A preview grants no authority. Reopen the retained request by ID after an uncertain response.

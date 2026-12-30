# Concrete connector lifecycle and application integration

Prepared migration `20261215001900_connector_lifecycle_registry.sql` extends the existing GitHub/ORCID connections, Gemini owner-key bindings, synchronization leases, signed push receipts and audit/activity records. The shared `POST /v1/connectors` endpoint and authenticated `read_connector_registry` RPC expose only the five concretely supported connectors. There is no arbitrary connector installer, new credential service, second synchronization queue or new hosted provider.

## Discovery and evidence

The caller/workspace-bound registry returns bounded capability definitions, current connection and credential revisions, retained health observations, synchronization state, current independent Gemini route evidence and fifty activity entries per page. Each field distinguishes operator configuration, stored credentials, observed health, current policy and execution authorization. Registry reads perform no external probe and never return credential values.

GitHub profile and ORCID public-works health originate from their authenticated server observations. Crossref/DataCite history comes from the existing caller activity journal and is explicitly unverified reporting; it cannot establish independent provider health. Gemini verification, provider health, strict-free route evidence, token counting, quota admission, context-transfer consent and inference authorization remain separate. Neither saved credentials nor model-list verification authorizes inference.

History uses the existing server audit and bounded caller journal. Pagination is a view of retained records, not a new immutable provider snapshot; concurrent records can shift later pages. No credential, OAuth state, prompt, repository body or selected DOI is copied into the connector lifecycle audit.

## GitHub credential revision and rotation

The existing encrypted GitHub connection now has a credential revision independent of profile/schedule revision, bounded outcome observations and an exact same-account reauthorization handoff. The initial value reflects an existing retained credential without inventing historical rotations.

Reauthorization requires current connection revision, credential revision and explicit consent. The existing one-use actor/workspace-bound state and PKCE callback are reused. A callback may replace the credential only for the same numeric GitHub account. The previous Vault secret is retired atomically, old synchronization leases are fenced, and earlier synchronization consent is stopped. Explicit new consent is required to enable synchronization again. The application requests no additional OAuth scopes; public repositories remain anonymous bounded metadata reads.

The existing synchronization consumer returns its lease, connection revision and credential revision with a bounded outcome. Stale consumers cannot settle another credential. Manual reads and leased synchronization record authenticated success/rejection/rate-limit/unavailable observations. Signed public push hints retain their signature, time and replay checks and can wake only already opted-in work. An uncertain OAuth exchange is never automatically replayed.

GitHub OAuth App credentials do not expose a refresh-token lifecycle in this supported contract. Replacement uses explicit reauthorization. ORCID retains only its public researcher identifier after `/authenticate` and discards the OAuth token, so no retained refresh credential is invented. Crossref and DataCite use anonymous exact DOI lookups. Gemini retains its existing caller-owned encrypted API-key replacement and verification contracts.

## Revocation and activation gates

Authenticated status, disconnect and stop-synchronization operations remain accessible when a connector's activation flag is disabled, provided its existing private service configuration is available. Authentication, current membership, exact revision and caller ownership are still required. New connection, provider reads, synchronization opt-in and Gemini verification/inference retain their activation gates. Read and revocation access cannot start work or restore a retired key.

Gemini keys belong to the active writable caller within a workspace. The corresponding native and compatibility controls follow that backend contract; they do not grant workspace administrative permissions. Save/disconnect use the current revision, verification preserves that revision, and no client reports success before the server confirms it.

## Retained application surfaces

Next.js displays connector capabilities, health provenance, retained history, exact credential rotation, stop-sync and disconnect controls, alongside the existing profile/ORCID/Gemini interfaces. Inert registry access remains available when optional execution features are off. Mutation BFFs compare the reviewed actor with the authenticated account before forwarding. The core receives the captured caller token, never a client-supplied identity. Changed browser accounts cannot mutate another caller's coincident revision.

SwiftUI, Jetpack Compose and Tauri expose native registry/history and supported profile, public record, synchronization and caller-key operations. Swift captures a single bearer plus session generation across identity checking and dispatch. Kotlin checks the expected actor inside its existing session mutex. Tauri keeps the session and fixed core routes inside Rust; Gemini management uses a narrowly bounded workspace path. All clients invalidate stale replies and refresh server state after changes.

Native OAuth connection/rotation uses a fixed approved HTTPS browser handoff carrying only actor, workspace, connector and reviewed revisions. The Next page must select that exact authorized workspace, match the authenticated account and current revisions, and obtain explicit confirmation before the existing provider callback cookie is issued. Opening a handoff URL performs no mutation. Tauri opens this fixed URL through the system browser from its local launcher; remote workspace webviews retain no privileged commands. No credential or native session token appears in the handoff URL.

The Python compatibility surface uses authenticated CSRF forms, the same core contracts and pure shared presentation DTOs. Direct-HTTPS OAuth works only when the operator's exact callback origin is that surface; it does not silently substitute another frontend. Its one-use cookie binds workspace, actor and provider state. Signed ORCID continuation remains a manual bounded page operation. Next.js remains the official product frontend.

## Source and remaining scope

Core paths: `connector_contracts.py`, `connector_registry.py`, `github_profile.py`, `github_sync.py`, `orcid_profile.py`, `gemini_byok.py`, `main.py` and existing allowlists/transports. Compatibility paths: `web_connectors.py`, `web_ai.py` and `python_web.py`. Next adds a shared connector schema, read BFF and registry panel; existing provider callbacks/lifecycle forms are integrated. Native clients add focused connection modules. Docker source lists and explicit exclusions include the required pure contracts and modules.

The five supported integrations retain their concrete permission boundaries. Additional external-action adapters, broader marketplace integrations and remaining full-platform requirements are not implied by this registry. Tauri's separate Studios DOI execution intake remains a source gap; its registry does not invent a lookup operation.

Source implementation is separate from runtime acceptance, configured OAuth applications/private brokers, approved credentials, external activation, platform builds/signing and production deployment. All acceptance and activation remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay, manual CI operations, provider requests, credential activation or production changes were performed.

# Versioned marketplace governance continuation

Prepared migration `20261215001600_marketplace_governance.sql` extends the existing private library versions, managed installations and `template_events` ledger. It adds no second marketplace service, credential store or execution engine. Supported agent/workflow definitions remain inert data until their separate execution authorization and resource admission.

## Exact installation review

The existing `/v1/library` endpoint now supports a typed `template_review` operation before installation or upgrade. PostgreSQL binds workspace, actor, template kind, publisher, exact source/version/fingerprint, target copy/revision, current listing revision/audience digest, compatibility manifest and current entitlement restrictions into a review digest. Install/upgrade submits that digest and rechecks the same source and audience atomically. A changed version, private group, policy revision or locally edited copy requires a fresh review.

The compatibility manifest comes from the actual workflow/agent validators. It lists supported capabilities, fixed-input digests, dependencies, conditional predecessors, execution permissions and declared output/support ceilings. It explicitly reports that exact prompt tokens have not been measured and that no execution is authorized. Internal `graph_advance` controller nodes, external-action adapters, credentials, context bindings and grants are excluded from installable definitions. Unsupported content cannot acquire compatibility by a client assertion.

Installed copies retain independent ownership. Updates are explicit and cannot overwrite a locally changed or published copy. Detachment preserves the user's data while removing managed-update linkage. Uninstallation, withdrawal, source deletion and publisher access changes retain the existing ownership boundaries. Source withdrawal does not erase an already installed private copy or grant permission to execute it.

Mutation responses include a dedicated immutable command receipt. All clients match action, command/copy identity, source/version/fingerprint, exact review digest and resulting copy revision before reporting success. The server can recognize an old exact command beyond the bounded recent-history page without rerunning it. Ambiguous responses require a fresh read, not an automatic mutation retry.

## Publication, private sharing and administration

Active owner/admin authors can publish their own current supported version to the workspace. Ordinary authors can explicitly share to authorized active individual contacts or an existing private project group. Private sharing expires within thirty days. Group sharing binds the current project group revision and exact membership digest; subsequent group membership changes stop visibility until the author reviews it again. It does not silently disclose a template to newly added members.

Every command binds the exact source/version/fingerprint, expected listing revision, explicit reason, immutable command UUID and author/admin confirmation. A listing change appends a publication, sharing or governance event in the existing template history. Previous definitions and events remain immutable. The prepared migration records retained legacy publication state as provenance; it does not manufacture new author consent.

Administrators can restrict a listing and later remove that restriction. Removing a restriction leaves the listing withdrawn; it cannot republish another author's content. Governance views expose only authorized metadata and never reveal the contents of an unshared template. Author/account deletion may null identity references while preserving event evidence. Current membership, publication status, sharing expiration and group audience are rechecked for every marketplace read and exact installation.

## Application integration

Next.js, the explicit Python compatibility interface, Tauri, SwiftUI and Jetpack Compose expose the same review and governance contracts. Their controls show complete definitions and readable dependency/capability information, freeze command identities before confirmation, and reject stale workspace/session responses. Native implementations use their existing authenticated bridge/session paths. They do not implement independent policy or grant authority.

The Tauri client adds owned template editing/import/export, version history, publication/withdrawal and governed sharing in focused native modules. Next.js provides a marketplace entry point that does not require an active AI worker. Python compatibility navigation follows the same rule. Library metadata and copying require the configured authenticated local backend and membership; inference/tool availability is checked only when the user separately runs a definition.

The core image includes `marketplace_governance.py`, and the compatibility image includes `web_marketplace.py`. The existing authenticated RPC allowlist adds only `review_template_installation` and `template_governance`. Existing library and installation RPCs remain authoritative.

## Status

This unit implements governance and exact-review gaps over the existing supported marketplace. It does not introduce a public cross-workspace marketplace, paid products, external subscriptions, new connectors, automatic updates or execution grants. Broader integration/phase/native requirements remain separate source work. Source implementation is distinct from runtime acceptance, migration application, external activation and production deployment, which remain pending.

No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed. No templates, memberships, settings, credentials or production data were changed by this source work.

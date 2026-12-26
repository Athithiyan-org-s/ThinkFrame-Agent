# Workspace-aware capability discovery

Prepared migration `20261215001800_capability_policy_visibility.sql` extends the existing `compute_availability` projection with additional entitlement restrictions. It depends on the existing graph/adaptation,013 entitlement and017 bounded video readiness contracts. It preserves every earlier migration identity and does not alter historical SQL.

## Physical availability and permission

The database still returns the actual registered listener, device, context profile, freshness, slots and cooperative availability. It adds a separate `policy_allowed` flag and bounded reason per listener. A workspace restriction cannot manufacture busy hardware, erase an allocation, claim actual utilization or change a registered model identity.

The existing role-denied execution kinds are combined with current subscription feature restrictions. The projection returns the effective lifecycle state, immutable policy revision and supported feature flags, explicitly marked as additional restrictions and `execution_granted: false`. It returns no billing terms, credentials, other members' individual usage or private context. Unmanaged workspaces retain their previous behavior. Expired, suspended or cancelled subscriptions are represented as restrictions without needing a write or automatic renewal during discovery.

Python validates caller/workspace binding, the policy schema, unique known execution kinds and bounded listener policy facts before presenting any route. Missing or malformed policy evidence is unavailable; it is not silently interpreted as unrestricted. The matching source migration is required before enabling the updated core image.

## Route and media presentation

Local route preview skips tokenizer work when the selected model/device or explicit graph planning is already policy restricted. It retains loaded context metadata without claiming a new exact prompt count. Hosted candidates use the same effective deny facts before readiness/measurement work; metadata catalog access remains separate from inference authorization.

The existing capability rows now distinguish disabled services, absent or busy registered processors and workspace policy blocks. Registered media routes and017 operation-readiness reports are filtered by their independently reported policy eligibility, including the selected CPU/GPU restriction. All retained clients consume these existing row/state contracts; they do not implement a second entitlement policy. Server-confirmed graph authorization, membership checks and atomic dispatch remain required even when discovery reports no additional restriction.

## Adaptive alternatives

The existing graph adaptation observation is filtered against the same current registered listener and entitlement facts. Restricted local/Gemini alternatives are removed, while released evidence, original node observations and root budgets remain intact. The canonical observation digest is recomputed, so a changed alternative capability set requires a fresh proposal review. This does not execute a model, grant a replacement permission or transfer context.

All existing admission, reservation, dispatch, revocation, cancellation, receipts and reconciliation continue to use their authoritative contracts. Discovery cannot revive a job, bypass a ceiling or reinterpret consent.

## Source status

Source files: the018 forward migration, `apps/core-api/capability_policy.py`, `neural_media.py`, `hybrid_routes.py` and core Docker module inclusion. Runtime acceptance, migration application, external activation and production deployment remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.

## Graph draft and exact-operation discovery policy · 2026-12-15

The existing Python graph planner now filters proposed tool, knowledge, media and Gemini capability hints through current actor/workspace discovery restrictions. Busy but policy-eligible registered media remains a proposal candidate, not an admission or grant. Exact tool, knowledge and media previews reject the matching feature restrictions before constructing an eligible operation review. Local and Gemini model previews for both graph drafts and retained graph nodes respect the agents restriction; disabled local inference does not invoke the tokenizer. Existing grant reads, cancellation, receipts, strict-free readiness, PostgreSQL admission and worker fencing are unchanged. This is an AAI-03/06/09, Phases 11/13/19 and S5 discovery-policy source increment in `apps/core-api/graph_routing.py` and `apps/core-api/hybrid_routes.py`; it adds no migration or new authorization authority. Runtime acceptance remains pending. No validation, CI operation, activation or deployment was performed.

Recovery provenance: original prepared commit `5bbf72688c5699e587cc6305621d2d922b6513ae`, common ancestor `a10aea99d043c19d099cee8f45c79c2a507f9923`, reconciled parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`. Both Python source blobs were unchanged from the common ancestor; the exact prepared blobs are retained. All concurrent knowledge024, semantic025, native audit, backup/recovery and semantic containment source is preserved. The commit containing this record is the reconciled source revision; independently confirm branch delivery. No new migration. Remaining source gaps include streamed PCM and broader phase/AAI/stack work. Runtime acceptance remains pending.

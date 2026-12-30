# Bounded video interval continuation

Prepared forward migration `20261215001700_video_intervals.sql` extends the existing neural-media graph authorization, admission, worker and private-artifact lifecycle. It depends on the independent media grants, root resource ceilings, entitlements and014 chunk ledger already in this branch. It adds no media queue or scheduler. Historical migration SQL, both66000 implementations and reserved15000100 remain unchanged.

## Independently reviewed operation

The registered `video-understanding` family accepts the exact `video-intervals` prompt with seed0. This is a separate media execution contract and grant; a short-video or pure-tool grant cannot authorize it. The review binds the actor, workspace, root, graph revision and node definition, operation digest, registered visual and speech artifacts, device, current private source version and full source SHA-256, bounded interval manifest, generation settings, resources and expiry. Source replacement or a different deployment requires another exact review.

The source is at most4MiB. The fixed requested presentation-time window is `[0,120000)` milliseconds, split into six adjacent20-second ranges. The manifest describes the requested window, not a measured full-file duration. Restricted MP4/QuickTime and Matroska/WebM layouts are handled through the existing bounded codec; unsupported layouts fail closed. The selected first video/audio streams are explicit. This is sampled visual understanding and measured extracted audio evidence, not continuous comprehension of every frame or arbitrary-duration processing.

Each interval has at most six visual samples, at least four seconds apart, retaining the decoded rational presentation timestamps. Audio retains measured16kHz PCM source ranges and actual CTC offsets. An audio interval can be timed, empty, short or untranscribed. Missing alignment is never fabricated. The normalized recognizer-input digest and full original source digest remain distinct.

## Capacity and exact worker readiness

The generator must advertise `video_intervals_ctc_v1`, and its independently matched speech service must advertise caption offsets for the pinned artifact. The worker records this operation-specific readiness against its registered route. The public `read_neural_operation_capabilities` projection cannot authorize execution. Legacy generators cannot claim a job requiring this capability.

The reviewed aggregate ceiling is six invocations,1980 reserved wall seconds and3960 reserved CPU seconds, plus six8192-byte checkpoints and one8192-byte final artifact. Each interval reserves330 wall and660 CPU seconds. The generator wait remains230 seconds; the larger independent reservation covers possible bounded delegated speech completion after cancellation. These are conservative ceilings, not measured CPU utilization. Existing short-video generator limits are narrowed to preserve their earlier delegated440-second CPU contract; old grants are not broadened.

## Durable progress and uncertainty

The existing neural parent job, long-form manifest and chunk-attempt tables are reused. Each interval has one immutable attempt consumed before dispatch. A parent replacement can resume only intervals never started; it cannot repeat an ambiguous generator or speech call. Worker identity, lease, execution fence, exact grant and private source are rechecked at admission and publication.

Authenticated checkpoints retain immutable ranges, attempt identity, model/source identity, bounded evidence bytes, content digest, elapsed wall time and independently reported process-release status. Unknown release keeps processing holds unresolved. A complete parent result requires all six published checkpoint receipts, complete timed or empty audio evidence for every interval, and at least one actual visual observation. Published partials do not establish parent success.

The final private artifact is a bounded deterministic index and excerpts of those exact checkpoint receipts. It performs no further inference. Existing cancellation, erasure, expiration, retention and receipt settlement remain authoritative. Deleted or inaccessible sources leave only permitted retained metadata; no export reconstructs erased content.

## Application integration

Next.js, the Python compatibility surface, Tauri, SwiftUI and Jetpack Compose display interval states, exact source/graph identities, measured frame/audio clocks, partial coverage and uncertain process release. Private exports require current source access and a matching published checkpoint. Clients verify the bytes and SHA-256 before presenting a downloadable text artifact. Existing parent cancellation, erasure and final-output controls remain in place. Video observations are not advertised as editable aligned caption tracks.

The shared workflow endpoint accepts the bounded `video_intervals` read/export contract. No privileged service checkpoint RPC is added to the user allowlist. The planner can propose this supported profile, but only exact independent approval and current readiness can admit it.

Source paths include `video_interval_contracts.py`, `video_interval_media.py`, `video_interval_worker.py`, existing graph/neural/workflow modules, `services/model-training/video_intervals.py`, retained client panels and the017 migration. Core and compatibility image source lists include their required pure contracts. Explicit Docker context allowlists also include the previously omitted graph, entitlement, marketplace, speech, codec and promotion modules; exclusions for unrelated files remain.

## Status and continuation

Source implemented: this bounded video operation, private progress/export and retained application integration. Source incomplete: arbitrary-duration media, independently supported caption regeneration/alignment workflows and remaining broader platform requirements. Approved artifact availability and independent runtime evidence are external prerequisites. Runtime acceptance, external activation and production deployment remain pending.

No tests, verification builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed. Source delivery is recorded separately by confirmed local/remote commit identities in the integration checkpoint.018 capability-policy discovery and019 connector lifecycle source continue independently; no entire phase or technology sprint is marked complete.

# Private caption regeneration and immutable timing tracks

## Implemented contract

Prepared migration `20261215002100_caption_regeneration.sql` extends the existing neural caption revision ledger. The workflow operation `caption_regeneration` has `candidates`, `review` and `adopt` actions. It does not dispatch inference: the candidate must already have succeeded through an independently authorized neural caption job.

A candidate belongs to the same caller and workspace and matches the original private source object, version, source token and full source SHA-256. The database rechecks the retained result bytes, published digest/size/MIME, registered route model/revision/artifact/device identity, execution fence and publication receipt. The source object must still be available to the caller. A different source, missing result, expired track or changed publication cannot be substituted.

Review returns the real generated CTC cues, source/model/device provenance, retention deadline, exact artifact digest and a private SRT or WebVTT preview. Adoption binds a prospective request UUID, current caption version and head digest, original generated revision digest, independent candidate receipt and canonical review digest. Explicit consent is required. The server checks that the submitted review still describes the same retained bytes before appending a revision.

The new generated revision can replace the current timing track. Text-only edits bind `expected_timing_revision` and preserve every ordered interval from that track. An old client that omits the timing identity can still edit a revision-zero track; it cannot silently edit a newer generated timeline. User-edited text and user-supplied language remain distinct from generated transcription and model-reported language. No manual timestamp alignment is fabricated.

## Immutable identity, retries and deletion

An adoption request has an append-only receipt. A retry with the same request and digest returns the historical receipt together with current caption history, even when the head has advanced or that copied track is no longer available. A conflicting reuse of the request UUID fails. Revision additions stop at63; version64 remains available for final explicit erasure.

Deleting or expiring an independent generation redacts only payloads derived from it. The history retains digest/provenance metadata and marks those revisions unavailable. Read/export cannot reconstruct erased cues or bytes. Export retention is bounded by both the original parent and the independently generated source. Erasing the parent caption edits retains the existing erase behavior and adoption identity history; removing the parent job uses the existing private job lifecycle.

Generated SRT/WebVTT bytes are checked against their digest and actual cue serialization. Format conversion uses the same retained cues and explicit language/provenance. Clients confirm artifact byte counts and SHA-256 before download/export and clear stale reviews when the actor, workspace, parent or head changes.

## Storage and resource attribution

Retained revision copies consume bytes. A new per-root caption-copy attribution counter is included in the existing graph media storage reservation, with atomic ceiling checks and current media entitlement checks before additional copies. Existing retained copies are backfilled as actual retained bytes; existing overcommit is displayed rather than discarded. Erasure/deletion releases only the actual copied bytes once.

The existing `caption_storage` / `private_artifact` resource records remain authoritative. Tombstones report zero retained bytes with an erased state; no duplicate resource category, processing charge or model-token charge is introduced. Original neural job processing settlement is unchanged.

## Client and service integration

| Surface | Integration |
| --- | --- |
| Python/FastAPI | Typed candidates/review/adoption DTOs, authenticated workflow dispatch, current workspace membership, private storage gate and existing RPC transport. |
| Next.js | Shared strict caption/regeneration schemas, same-origin BFF, verified actor header, exact review and immutable receipt confirmation, history availability and private export. |
| Python compatibility forms | Existing secure session and CSRF checks; explicit candidate review, exact hidden actor/workspace/request/head/digest binding and server-confirmed adoption. |
| Tauri | Existing Rust-owned session/workflow bridge; local-only controls for candidate review/adoption, current history, erased-state presentation and verified exports. |
| SwiftUI | Native exact-review confirmation, caller/workspace/request binding, immutable receipt/history distinction and authorized export. |
| Jetpack Compose | Equivalent native lifecycle-aware review/adoption/history state, current session binding and authorized export. |

Core and compatibility image source lists include the new backend/form modules. No second frontend, queue or authorization service is introduced.

Main source: `apps/core-api/caption_revisions.py`, `caption_regeneration.py`, `workflow_api.py`, `offline_api.py`, `web_caption_regeneration.py`, `web_media.py`; Next caption contracts/panels and workflow bridge; the existing caption modules in each native client; migration021.

## Delivery and remaining boundaries

The preceding020 unit is confirmed on PR90 at remote `93c2af5c3867bcb95fbd8b5fafab2ad6d390c102`, tree `0bfe0f5ee9353d8210598a5f0083334fce782ab0`, equivalent to preserved local checkpoint `a87a96ff1e5fef6ea44adc03ac84147970475384`. The current caption unit is separately committed/delivered; its exact identity must come from the subsequent confirmed checkpoint.

Source implementation is separate from runtime acceptance. Model/runtime availability, approved artifacts and operator activation remain external dependencies. This unit does not establish arbitrary-duration transcription, independent subtitle-alignment verification, or completion of all Phase16/20, AAI or technology requirements. Managed training022, internal billing023 and the Tauri DOI intake continuation remain separate source units. Runtime acceptance, migration application, external activation and production deployment remain pending. No tests, verification builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.


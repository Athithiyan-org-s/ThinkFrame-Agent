# Bounded PCM caption continuation

Migration `20261215001400_longform_media_chunks.sql` extends the existing graph authorization, neural-media job, worker, private artifact and resource ledgers. It depends on the prepared operation-specific authorization, caption, revision, resource and entitlement migrations 006–013. It creates no second queue or scheduler and does not change historical SQL.

## Exact authorization and source timeline

The new graph operation is `captions-long` with seed zero and an independently reviewed CPU `speech-caption-srt` or `speech-caption-vtt` registered deployment. Its source must be one complete uncompressed WAV or AIFF file, at most 4 MiB, longer than 20 seconds and at most 120 seconds. PCM rates are 8–48 kHz, one or two channels, and integer samples of 8, 16, 24 or 32 bits. Unsupported container layouts, compressed sources, truncated samples and fractional AIFF rates are rejected.

The Python review reads the private source bytes and measures their real sample layout. A canonical manifest binds the source digest, size, sample rate, channel/sample width, frame count, data offset and ordered contiguous ranges. Two to six balanced ranges cover the complete source without gaps or duplicated samples. Each range is at most 20 seconds. AIFF sample conversion only normalizes byte order and unsigned 8-bit representation for the existing WAV processor; it does not resample or invent timing. The digest of every exact normalized chunk is included in the review.

Approval retains actor, workspace, objective, current graph revision, node definition, dependency receipts, exact operation review, registered model/artifact/device, private source version and digest, generation parameters, output format, expiration and revocation. The independent aggregate contract reserves every allowed chunk attempt and private checkpoint. Existing short-caption grants and direct submission cannot authorize this larger operation.

## Existing worker and bounded recovery

The existing neural worker claims the parent job and uses the existing generator contract for each chunk. PostgreSQL atomically creates an immutable chunk attempt before processing. Each range permits at most two attempts, each with its own identity, worker fence and input digest. The parent retains its existing 300-second maximum request window and at most two durable attempts. A new chunk also checks the current workspace entitlement restriction. Existing private receipts may settle after a subscription restriction changes.

Every admitted chunk reserves its full 230-second processing wall allowance and 440-second CPU allowance. The independently approved aggregate is therefore `chunk_count × 2` times those ceilings. These reservations are capacity bounds, not measured CPU utilization. A parent timeout does not prove that an external generator or recognizer stopped. Interrupted or uncertain work retains its conservative admitted reservations; it is never reported as released solely because the socket closed or the parent became terminal.

Published partials require a current lease/fence, exact source digest, canonical generated SRT/WebVTT, valid measured CTC timestamps and confirmed generator completion. Checkpoint bytes and digest are immutable. Replacement parent attempts read existing published ranges and process only eligible incomplete ranges under the attempt ceiling. Failed or silent ranges do not acquire fabricated cues. Source deletion, revocation, expiration or changed deployment prevents fresh work.

## Final output and partial retention

Chunk caption timestamps are local CTC measurements. Source-relative timestamps add the immutable sample offset converted to milliseconds. The final output must include every range in order and remain within 128 cues and 16 KiB. The worker assembles it; PostgreSQL independently reconstructs the same canonical bytes from every authenticated checkpoint before publication. Oversized aggregation fails with retained partials instead of silently dropping evidence.

An authenticated progress operation reports parent state separately from chunk completion, attempt fences and process-release evidence. A retained published chunk can be privately exported even when the parent did not succeed. Export verifies checkpoint bytes, source version and digest, converts only between canonical SRT/WebVTT and returns a new byte/digest receipt. When the private source is unavailable, progress metadata remains readable but cue bytes are withheld. Existing parent deletion and retention remove private checkpoints without reconstructing erased input.

Root resource reporting uses existing resource and evidence-basis enums. It includes per-chunk admitted processing ceilings, measured worker wall duration, private checkpoint storage and process-release uncertainty. Terminal settlement releases only never-admitted capacity and unused storage. Admitted processing remains conservatively charged, including unsuccessful attempts; deletion cannot erase an unresolved processing hold.

## Retained applications

Next.js, Tauri, SwiftUI, Jetpack Compose and the explicit Python compatibility interface expose progress only when the authoritative neural metadata identifies a long-form job. They check actor/workspace/job/graph/source identities, display ordered sample ranges and attempts, and verify partial export receipts. Existing cancellation, deletion and final caption-edit controls remain connected to their original contracts. No client infers parent success from a few completed chunks.

The core image includes the PCM parser, progress/export model and worker continuation. The compatibility image includes only the shared receipt model needed for presentation; its privileged RPC import remains lazy. The authenticated API exposes only `read_neural_longform_progress`; chunk admission/publication/checkpoint RPCs are service-only and absent from the user RPC allowlist. The planner may propose the bounded operation but cannot authorize it.

## Status and remaining source

This unit implements bounded source-range audio caption continuation. It does not claim arbitrary-duration audio or video processing, continuous video comprehension, subtitle alignment without evidence, automatic neural-model activation, or physical resource partitioning. Full long-form video, larger bounded batches and additional supported audio/video operations remain source work. The subsequent CPU recognizer source now adds process-level cancellation and confirmed reaping as described in [the speech lifecycle contract](../operations/SPEECH_PROCESS_LIFECYCLE.md). These durable chunk contracts still preserve uncertain reservations when a response is missing; runtime acceptance of the stronger containment remains pending.

Source implemented for this bounded unit; runtime acceptance, migration application, model/service activation and production deployment remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were run. No model artifacts were downloaded or activated.

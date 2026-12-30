# Exact streaming PCM captions — migration 026

Status: source implemented; runtime acceptance, approved model activation and production deployment remain pending. No test, build, lint, formatting, type, browser, database, migration replay or CI validation was run. No service or infrastructure was activated.

## Scope and architectural continuity

The new `captions-stream` graph operation processes one finite private PCM WAV or AIFF source using the registered CPU CTC caption deployment. It uses the existing graph controller, append-only authorization history, neural-media durable queue, compute allocations, worker leases, private output store and media chunk ledger. It introduces no queue, scheduler, model download, hosted transfer or blanket graph consent.

The earlier `captions`, `captions-long` and `video-intervals` contracts retain their original operation identities and limits. A prior short-media authorization cannot select the new processor, acquire its longer completion window, or increase its transcript size. Direct `neural_media` submission rejects the new operation; it requires an independently reviewed graph operation.

This unit supports finite, uncompressed integer PCM. Compressed audio, streaming video, neural video generation and arbitrary duration are outside this profile. Existing supported processors remain independently available through their retained contracts. Speech capability is advertised only when the exact approved model, artifact, revision, CPU identity and timed CTC capability are present.

## Independently reviewed limits

| Resource or identity | Streaming contract |
| --- | --- |
| Operation / execution schema | `captions-stream` / `thinkframe.neural-pcm-streaming.v2` |
| Required worker capability | `pcm_stream_ctc_v2` |
| Whole private source | More than 20 seconds through 600 seconds; 44–33,554,432 bytes |
| Sample profile | 8,000–48,000 Hz; 1 or 2 channels; 8, 16, 24 or 32 bit integer PCM |
| Source identity | Actor, workspace, object ID, object version, private token and measured whole-source SHA-256 |
| Immutable ranges | 2–30 contiguous balanced ranges, each at most 20 seconds and 4,194,304 normalized WAV bytes |
| Range identity | Ordered ordinal, exact source start/end sample, normalized input length and SHA-256 |
| Per-range attempts | One admitted generator invocation; a recorded attempt is never replayed |
| Parent attempts | At most 2 durable claims, to continue unstarted ranges and reuse released checkpoints |
| Per-range processing hold | 100 wall seconds and 180 CPU seconds: 20 for the generator child and 160 for the independently supervised speech child |
| Aggregate processing hold | At most 3,000 wall seconds and 5,400 CPU seconds, reserved before admission |
| Explicit completion window | At least `chunk_count * 100 + 60`, at most 3,060 seconds; zero scheduling delay |
| Partial private artifact | At most 128 cues / 16,384 bytes per range |
| Final private transcript | At most 2,048 cues / 262,144 bytes; every range must have a released checkpoint |
| Retained output reservation | `chunk_count * 16384 + 262144`, at most 753,664 bytes |
| Temporary spool | Exact source length, at most 33,554,432 bytes; one anonymous spool per process |
| Declared working envelope | 33,554,432 bytes separate from the anonymous source spool and registered model memory |

The completion window is a distinct `media_completion_seconds` field on the existing graph preview/submit command. Existing `seconds` retains its 30–300 second meaning for other route contracts. The exact new window is included in the selected execution contract, the review digest, immutable grant and dispatch review. Authorization and admission require enough time remaining before the original root expiration. They never extend a root or grant expiration.

The shared enqueue function retains its ordinary five-minute deadline ceiling. A narrow exception verifies the current exact streaming grant, service-role controller identity, actor, workspace, request, root, permitted attempts and independently reviewed completion window before inserting into the same durable job ledger.

The root's existing 3,220 wall second and 6,160 CPU second ceilings are unchanged. Owner-configured lower ceilings still block admission. CPU budget units are admitted execution ceilings, not measured CPU utilization. Worker elapsed time is observed wall time. Compute process-slot occupancy and hardware telemetry remain separate evidence. No VRAM partitioning or utilization is inferred from a cooperative lock.

## Bounded source handling

`streaming_pcm.py` downloads authenticated private Storage bytes in 64 KiB blocks into a mode-0600 unlinked temporary file. It never retains or base64-encodes the full source in memory. The request uses the existing fixed backend origin and caller or fenced worker identity; no client URL, redirect, public object or client-supplied source hash is accepted as proof.

Source metadata is resolved before and after preview. Workers reread the exact graph grant and source version after spooling and before and after generation. The complete source SHA-256, finite container structure, integer sample rate, declared frame count and byte layout must match the reviewed manifest. A container scan has a 256-record bound. Each normalized range is materialized and hashed separately; WAV/AIFF sample order, channel count, sample width and source sample offsets remain explicit.

Temporary capacity is checked before opening the anonymous file and the per-process slot prevents overlapping spools. Core and worker deployment definitions must supply the bounded private temporary directory and memory allocation. The source spool is closed on completion, error or cancellation. Its ephemeral bytes are distinct from retained output storage; the 753,664-byte retained-output ceiling does not purport to cover the temporary source file.

## Worker admission and process release

`read_neural_operation_capabilities` includes the new operation only through authenticated worker observations in the existing readiness table. A worker using the earlier protocol cannot claim streaming jobs merely because it supports ordinary captions.

The existing controller rechecks released dependency receipts, exact grant, membership, workspace restrictions, registered deployment, operation readiness, root capacity and queue capacity before atomic admission. The neural worker obtains the same device-bound compute allocation and durable lease as earlier jobs. Chunk admission checks the immutable sample identity, current execution fence and remaining completion window, then consumes its 100/180 hold before the socket invocation.

The internal child operation is `captions-pcm` with schema `thinkframe.neural-pcm-caption.v2`. The disconnected generator independently accepts only the reviewed canonical PCM WAV range. Its wrapper has a 20 CPU second ceiling and cannot invoke a compressed-media decoder. It delegates to the existing speech supervisor with ceilings of 80 wall seconds and 160 CPU seconds. Startup, input, output, process lifetime and process-group collection are bounded. A complete response is returned only after the generator child has exited and been collected; the speech service similarly responds after its child has been collected.

An interrupted socket, timeout, invalid receipt or lost fence proves no process release. Such ranges retain their admitted holds and are not invoked again. Failure to collect a spawned generator process makes the generator unavailable to every operation until operator recovery. The parent may continue unrelated unstarted ranges when the existing durable lifecycle permits, but it cannot publish complete success with missing evidence. An over-limit measured duration is omitted rather than falsified as the configured maximum.

PostgreSQL independently reconstructs final captions from every immutable private checkpoint. Missing ranges, wrong normalized input hashes, unconfirmed process release, changed source versions, excess cue count, excess bytes or changed final content prevent publication. Parent cancellation and erasure reuse the existing commands. Deleting private artifacts does not refund unresolved processing holds or permit a stale worker to recreate the data.

## Caption revision and regeneration lifecycle

The public `CaptionView`, regeneration candidates and regeneration review carry a parent-derived `limits` object:

- Version 1 retains 128 cues, 16,384 bytes and the existing source-clock profile ceiling of 120,000 milliseconds.
- Version 2 permits 2,048 cues and 262,144 bytes; `duration_ms` is the actual measured whole-source duration, `floor(frame_count * 1000 / sample_rate)`, at most 600,000 milliseconds.

The client cannot choose these limits. SQL derives them from the retained immutable execution contract, independently serializes submitted edits and enforces the parent profile when inserting a revision. A caller supplies ordered text changes only; original or explicitly adopted generated timing remains immutable. Generated and user-edited provenance and model-reported versus user-supplied language remain distinct.

Revision, history, private SRT/WebVTT export, erasure and completed-receipt adoption use the existing lifecycle. A new generated track is adopted only after separate exact owner review, with the original parent head and current source identity bound to the request. Streaming reviews use `thinkframe.caption-regeneration-review.v2` and bind the exact destination-parent limits. Earlier v1 review digests and saved generation receipt JSON retain their original shape. Candidate tracks exceeding the destination parent's bounds are excluded.

The complete text editor payload is bounded at 1 MiB only for `caption_revisions` with action `append`; every other workflow command retains its 64 KiB bound. Content type, body read time, length, duplicate JSON keys, finite values, exact command fields, caller authorization and SQL profile checks remain authoritative. The transport exception itself grants no larger caption profile.

Private progress distinguishes the parent execution state from published partial checkpoints. A partial export converts real chunk-relative CTC times to source sample-clock times and supplies a new export SHA-256 alongside the original checkpoint SHA-256. After source deletion metadata can remain readable for cancellation and erasure, but caption bytes are not released. Current membership, private version, job retention and generated-receipt availability are rechecked.

## Contract and file inventory

Backend source:

- `apps/core-api/streaming_pcm.py`: finite PCM spool, source manifest and exact execution contracts.
- `apps/core-api/streaming_caption_worker.py`: existing-worker range admission, fencing, checkpoints and complete aggregation.
- `apps/core-api/streaming_caption_media.py`: strict progress DTO and authenticated private partial export.
- `apps/core-api/neural_worker.py`, `neural_media.py`, `graph_media_authorization.py`, `graph_routing.py`, `hybrid_routes.py`: readiness, source review, independent grants, typed dispatch and metadata integration.
- `apps/core-api/caption_revisions.py`, `caption_regeneration.py`, `workflow_api.py`: authoritative serialization, parent-specific limits, exact adoption and bounded API dispatch.
- `services/model-training/pcm_caption.py`, `neural.py`: independent canonical PCM processor validation and supervised child lifecycle.
- `supabase/migrations/20261215002600_longform_pcm_streaming.sql`: additive exact grant, admission, source, checkpoint, publication, retention and caption-profile contracts.

Caller RPCs added: `read_streaming_pcm_sources` and `read_neural_streaming_progress`. The existing `read_graph_media_authorization` receives a distinct overload with required `p_completion_seconds` for recovery of streaming requests. The authorization receipt shape is unchanged. The workflow operation is `streaming_captions` with `read` or `export`; its view schema is `thinkframe.streaming-captions.v2`.

Service-only RPCs added: `read_neural_streaming_checkpoint`, `begin_neural_streaming_chunk`, `publish_neural_streaming_chunk`, `interrupt_neural_streaming_chunk`. Existing media publication retains its nine-argument exact-contract RPC. The eight-argument legacy publisher still cannot publish an automatically authorized graph job.

Neural job metadata adds `streaming_captions`, default false for older snapshots. It is mutually exclusive with `longform` and `video_intervals`. Source inclusion, scoped transports and all retained application surfaces are integrated in the coordinated 026 implementation checkpoint.

## Remaining acceptance and source work

Runtime acceptance must separately exercise the approved exact CPU CTC model, a real finite PCM container, tokenizer timing output, worker restart, cancellation during inference, temporary storage pressure, membership/source revocation, private partial exports, full transcript publication and conservative unknown-outcome accounting. Migration application must use the existing history-aware staging procedure, preserving both original 66000 files and reserved staging identity 20261215000100. None of those operational actions was performed in this implementation session.

Longer compressed audio and video require their own bounded decoder, source-clock, chunk/interval, resource and authorization contracts. This unit does not relabel the earlier 120-second sampled-video window as continuous or complete long-form video understanding. Other Phase 16, AAI and platform requirements remain recorded in the shared continuation checklist.

## In-flight source authority for streaming PCM · 2026-12-15

Extend the delivered026 source without changing any reviewed operation, range, resource or database contract. The existing private source resolver is re-read before, every five seconds during, and after the bounded source transfer; current actor/workspace/source version and worker fence must still match. The same existing fenced neural context read guards each consumed PCM socket invocation. On lost or unavailable authority, computation is disconnected, publication is suppressed, and a consumed attempt is conservatively left for existing durable reconciliation rather than replay. Concurrent observed authority loss takes precedence over completed work. The outer guard remains within the exact original grant and job deadlines. Anonymous spools close after the transfer task is cancelled and joined; no native release is inferred from coroutine/socket cancellation. Source files: `apps/core-api/streaming_pcm.py`, `apps/core-api/graph_media_authorization.py`, `apps/core-api/streaming_caption_worker.py`. Applies to Phase16/17, AAI-06/07/09 and S5/S6. Existing026/027/028 and prior source units are preserved. Separate concurrently recorded029 final-synthesis successors and030 governance audit identities remain reserved; no competing migration is introduced. Runtime acceptance and external activation remain pending. No tests, validation commands, CI inspection, migration application or operational actions were performed.

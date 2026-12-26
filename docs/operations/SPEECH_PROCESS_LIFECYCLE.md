# CPU speech process lifecycle

The CPU speech service now supervises one isolated recognition process per request. It preserves the existing Unix-socket status, transcript and timed-caption frames, approved artifact digest, workspace binding and CPU identity. The existing resident CUDA path remains separately configured; it is not an automatic fallback.

## Admission and bounds

Before advertising readiness, the supervisor loads and verifies the approved model in a bounded probe child. The parent never retains model weights or forks an already loaded Torch runtime. Each recognition request repeats approved-artifact loading and compares the resulting model/revision/digest/device/workspace/caption capability receipt with the initial identity.

The child receives at most 4 MiB of input through a pipe. Process creation has a five-second deadline, processing an eighty-second wall deadline, and cleanup a five-second grace period. The child enforces at most 4 GiB of address space, 160 CPU seconds, a bounded file descriptor count, no core dumps and bounded output files. The optional pinned FFmpeg child has its own 60 CPU-second limit and existing twenty-second decode deadline. Input paths, client commands and model output cannot select the codec executable.

The caption generator's own CPU ceiling is 220 seconds, retaining the existing total 440-second delegated computation envelope. These are operating-system limits and conservative admitted capacity; they are not independently measured CPU utilization. Model loading counts inside the child limits. An artifact that cannot load within those bounds remains unavailable.

## Cancellation and process release

Each inference child starts a new session/process group with parent-death protection. The Linux supervisor acts as a subreaper. Client disconnect, timeout, malformed output or cancellation kills the exact process group and collects the child and its descendants. A complete response is forwarded only after process-group release and reaping are confirmed. The output frame is bounded to 16 KiB plus a bounded identity header; transcript responses retain their smaller existing limit.

If process creation finishes ambiguously or reaping cannot be confirmed, the supervisor marks itself unavailable and does not admit replacement inference. Deferred cleanup retains the exact pending process identity. Closing a socket alone still provides no release evidence to a durable worker. Existing neural and long-form ledgers retain uncertain reservations and fencing; this source does not manufacture a database receipt or refund an unresolved attempt.

The supervisor accepts at most three bounded socket connections and one inference at a time. Its shutdown cancels active handlers, reaps their process groups and preserves parent-death protection for unresolved creation. Compose and local Terraform enable an init process for speech/neural containers; private networking, read-only model mounts, non-root identity and existing process limits remain.

## Source and activation

Files: `services/model-training/speech.py`, `neural.py`, `compose.speech.yaml`, `infra/terraform/local/speech.tf` and `main.tf`. No database migration or new worker queue is required. No model was downloaded, activated or changed. No service, container or infrastructure was launched.

This unit supplies process containment source for the CPU recognizer used by bounded captions. It does not assert runtime acceptance, hardware-level partitioning or a stronger cancellation guarantee for the separately configured resident CUDA path. Platform execution, artifact eligibility and production deployment remain pending their separate authorization. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.

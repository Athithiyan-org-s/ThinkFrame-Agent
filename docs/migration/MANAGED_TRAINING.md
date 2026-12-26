# Managed offline training and fine-tuning

## Source scope

Prepared `20261215002200_managed_model_training.sql` connects the existing
offline PyTorch/Transformers trainer to the existing PostgreSQL durable job
ledger, compute admission and authenticated application contracts. It adds no
second queue, automatic model activation, hosted training or model download.
The registered trainer supports the existing classification and causal-language
model modes, full training or a selected final-block fine-tuning scope, and
exact optimizer/RNG checkpoint resume. Existing reviewed promotion, selection,
rollback and retirement tools remain the model activation boundary.

The preceding Tauri research unit is confirmed at remote
`6549f3f9fddb11c0ab33120a8aa00c2f9432e78c`, tree
`9cf75a693a8a24fea2b6c6319ee1dea2e325335b`, equivalent to preserved local
`cf053f8e3d6d04ac4581858692411e972b5a458f`. These are separate commit identities.
The new training source has no runtime acceptance or external activation claim.

## Exact authorization and policy

An operator supplies an immutable inventory at
`/run/thinkframe/training.json`, pinned by
`THINKFRAME_TRAINING_REGISTRY_SHA256`. Its shape is
`{"profiles":[{"sha256":"<profile SHA-256>","profile":{...}}]}` with at most
sixteen profiles. Profile SHA-256 covers sorted compact UTF-8 JSON with every
required `TrainingProfile` field, including explicit null values. An inventory
entry must match its exact actor and workspace, approved model and artifact
manifest, dataset digest and consent manifest, optional resume manifest,
runtime versions, training mode and configuration, physical device, resource
ceilings, expiry, retention and operator review reference. Identifiers and
digests must be real independently reviewed input evidence, never generated
example attestations.

The current owner or administrator reviews one immutable proposed job UUID
through `/v1/training`. A review is not execution authorization. Submission
requires the exact profile SHA-256, review digest and explicit consent. The
PostgreSQL transaction rechecks current membership, role restrictions,
`local_inference` plus `cpu_compute` or `gpu_compute`, current subscription
revision, workspace/member daily and monthly job limits, concurrent admission
and reserved compute-time ceilings. Training does not acquire an unrelated
feature grant. Existing `local_chat` restrictions also constrain training.
No objective, specialist or model can grant itself training permission.

| Contract | Supported bound |
| --- | --- |
| Registered inventory | At most 16 independently reviewed profiles |
| Modes | Classification or causal language model |
| Epochs / batch | 1–3 epochs; batch 1–8 |
| Steps / time | At most 15000 steps; 30–7200 seconds |
| Profile memory | 512–32768 MiB |
| Profile private storage | 1 MiB–32 GiB |
| Retention | 24–168 hours |
| Immutable attempts | At most 2 before dispatch |
| Admission | At most 1 active training job per actor and 2 per workspace, plus existing policy limits |
| Client projection | At most 16 offers and 30 current actor jobs per request |

The profile fixes PyTorch 2.9.1 (CPU or cu128 variant), Transformers 4.57.1 and
safetensors 0.6.2, matching the existing training image. Actual availability is a
separate operator dependency. No additional training framework is substituted.

## Execution and recovery

`training_worker.py` uses the existing durable-worker lifecycle and service
identity. Its fixed Unix socket reaches a supervisor with no network, a
read-only root filesystem and read-only approved profile inputs. The worker
rechecks current registry/profile availability and policy; the supervisor
independently rechecks mounted files, runtime/device identity and budgets.

Before the database dispatch barrier, the supervisor durably prepares the
exact job/fence binding. SQL binds that preparation receipt, then the run must
consume the same prepared identity before spawning. A missing output root or
marker never establishes that an execution did not occur. A retained unused
preparation can establish refusal only while the original live supervisor can
prove that it never consumed that preparation. After restart, ambiguous state
remains unresolved. Recovery reads exact receipts; it does not replay a
dispatched attempt.

Each attempt uses an immutable `/outputs/<job UUID>/<dispatch fence>/` path.
The supervisor owns bounded child processes, process-group cancellation,
parent-death protection, deadline and storage monitoring, and confirmed
process reaping before publishing a complete receipt. The managed child
writes checkpoint/output manifests last and preserves exact model, dataset,
optimizer and runtime provenance. It never promotes its own artifact.

The existing compute allocation and interval ledgers track reserved device
time, including interrupted attempts. An unresolved dispatched training
process retains a physical-device hold beyond the ordinary worker lease.
Measured child CPU time, reserved device time, occupied slots and hardware
utilization remain distinct. Missing storage measurement stays unknown; it is
not replaced with zero. A successful receipt cannot silently clear unknown
device release. Cancellation, read and erasure requests remain available when
new training execution is disabled.

## Private source, output and erasure

Reviewed profile inputs are mounted at
`/inputs/profiles/<profile UUID>/` with `model/`, `model-manifest.json`,
`dataset.jsonl`, `dataset-manifest.json` and optional exact `resume/`.
Callers cannot supply a path, command, arbitrary model repository or URL.
The trainer uses offline libraries only. Preserve the pinned inventory and
input versions while retained attempts still need reconciliation.

Output receipts bind job, fence, actor, workspace, profile/registry digests,
device, outcome, observed time, child CPU, storage measurement, checkpoint
digests and the final training manifest. They explicitly retain
`activated:false`. Checkpoints are bounded private results, not evidence that
an incomplete job succeeded.

Retention maintenance and confirmed erasure remove private output,
checkpoints and local private receipt/dispatch records after retaining a
minimal refusal/deletion marker. SQL clears private profile and receipt
content only after the supervisor confirms deletion. Unresolved process
release prevents unsafe erasure. Missing or replaced storage does not
reconstruct deleted prompts, datasets or artifacts and cannot authorize a
replacement execution.

## Retained applications

Next.js, the explicit Python compatibility surface, Tauri, SwiftUI and Compose
share the authenticated `/v1/training` contract. They display current registered
offers, exact review, server-confirmed admission, durable job state, immutable
attempt/fence/receipt evidence, retained checkpoints, cancellation, erasure
and unresolved reservations. No client optimistically reports a job as
authorized or completed. Read/maintenance paths remain usable when new
execution is disabled.

Next has a dedicated Training navigation destination and a Model Hub link.
The Python surface uses authenticated CSRF-protected forms. Tauri uses the
existing Rust-owned fixed API session bridge, keeping credentials and
privileged commands out of remote content. Apple and Android use their
existing secure sessions and scope-fenced asynchronous state. Training is
included in authoritative role/occupancy reports; its listener is excluded
from inference-model candidates.

## Service and infrastructure source

- `apps/core-api/training_contracts.py`, `model_training.py`, `training_worker.py`
- `services/model-training/training_server.py`, `managed_training.py`, existing
  `train.py`, `Dockerfile`
- Existing `durable_worker.py`, `worker_observability.py`, `capability_policy.py`,
  `usage.py`, `main.py`, authenticated RPC and fixed Go/gRPC bridges
- Next `lib/training.ts`, authenticated BFF, training workspace and navigation
- Python `web_training.py`, retained native Training components and entrypoints
- Core/compatibility source closures and explicit context inclusion
- `scripts/start_thinkframe.py` and `runtime_profiles.py` for an explicit isolated broker launch
- `compose.training-managed.yaml`, `compose.training-managed-cuda.yaml`,
  `compose.metrics.training.yaml`
- `infra/terraform/local/training.tf` and existing service/accelerator/operator
  configuration

Compose execution is explicitly opt-in. The Terraform profile defaults to null
and retains stopped-container defaults. Both select independently prepared
inputs and file-backed service credentials. The supervisor has a host-memory
ceiling, four-core CPU quota and bounded temporary files. It reserves approved
storage against a configured root budget and checks actual free space; an
operator filesystem quota remains an additional host control. CPU is default.
CUDA requires a reviewed physical UUID, separate explicit GPU-memory ceiling,
compatible approved image and the shared pre-existing physical-device lock.
Cooperative locks and allocator limits do not provide hardware VRAM partitioning.

The local launcher has an explicit `--managed-training` option for the broker.
It requires the existing isolated supervisor socket and pinned inventory at the
fixed private paths, `THINKFRAME_TRAINING_REGISTRY_SHA256` and the independent
`THINKFRAME_TRAINING_WORKER_SECRET` file reference. It never starts the
supervisor, downloads inputs or activates a model. Worker credentials remain
absent from both frontend environments. The option is excluded from landing
and hosted profiles; Redis wakeups use the existing optional coordination.

The private training metrics endpoint uses loopback port 8068 and the existing
scrape secret. The operator dashboard uses the existing worker selection and
aggregate metrics without publishing prompts, input paths or tenant identity.
No metrics or dashboard listener is automatically activated.

## Status and next source

Source implemented for this bounded managed-training unit. Existing operator
promotion/rollback/retirement utilities remain separately reviewed activation
steps. Actual approved profiles/artifacts, mounted credentials and device
availability are external dependencies. Runtime acceptance, migration
application, activation and production deployment remain pending.

No tests were added, changed or run. No build, lint, format/type check, browser
or database validation, migration replay, manual CI inspection, infrastructure
provisioning, paid operation or model activation was performed. Prepared022
does not alter historical migrations, either66000 original or reserved15000100.
023 internal invoice lifecycle and024 knowledge source reconciliation continue
independently; the broad phase/AAI/technology scope is not marked complete.

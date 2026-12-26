# Isolated local training (Sprint 6)

The training runner uses local PyTorch/Transformers weights with safetensors,
no remote code, no provider credentials, and no network during container
execution. CPU is the default; the CUDA image selects the pinned cu128 PyTorch
wheel and one explicitly provisioned GPU. GPU allocator fraction is bounded,
but is not a hard bound on all CUDA driver/workspace allocations. No fallback
from an explicitly requested GPU to CPU. Real GPU/driver compatibility remains
unverified.

Use private read-only model and dataset mounts, and separate writable private
output/checkpoint paths. Create an independently reviewed model JSON with exactly
`model_id`, `revision`, `license`, `license_review` (review record reference),
and `artifacts` mapping each flat regular model file to SHA-256. Do not include
the manifest inside the approved model directory. Dataset manifest fields:
`dataset_sha256`, `license`, `consent_reference`, `purpose`,
`approved_for_training` (true). Review both manifests and pin their digests.
These records express operator approval, not an automated licensing determination.
Never use private workspace data without appropriate consent.

The CLI requires `--approved-data`, model and dataset manifests and their exact
digests. It bounds example size/count, parameter count, steps, wall-clock
checks between batches, epochs, batch size, CPU threads, and optional CUDA
allocator budget. Epoch checkpoints contain safe weights, tokenizer and
provenance; the optional bounded resume-state profile adds AdamW accumulators
and CPU/CUDA RNG tensors in safetensors. No optimizer pickle is accepted. Interrupted outputs without the final manifest are not publishable.
Container memory, CPU, PID and external time limits supplement Python budgets.
No checkpoint is published to a hosted service or automatically installed for
inference.

The optional Compose file defines separate CPU and CUDA training profiles.
Use the explicit training command with local paths, license/consent manifests,
and approved digests. Output root must exist with permissions for UID 65532;
use a new output subdirectory for each run. No training, model conversion,
download, GPU activation or deployment was performed by this change.

## Transformers inference

The same Python local completion adapter can use an explicitly selected
Transformers/PyTorch causal model instead of llama.cpp. Choose
`compose.yaml` + `compose.torch-ai.yaml` (not the GGUF overlay). The
`local-ai` profile exposes the same authenticated loopback-only listener
at port 8040; the local durable-worker profile remains compatible. Set
`THINKFRAME_TORCH_MODEL_DIR`, `THINKFRAME_TORCH_MODEL_MANIFEST_PATH`, and
`THINKFRAME_TORCH_MODEL_MANIFEST_SHA256` to the independently approved,
read-only model directory and exact manifest. Use the existing model-token
file configuration. The manifest must include a usable local chat template,
safe weights, revision, license review, and exact artifact hashes. No model
download, remote code, tool calls, or hosted fallback is supported.

For CUDA, also select `compose.torch-cuda.yaml` and explicitly choose one
GPU and its memory admission budget. Allocation limits are not a dedicated
VRAM partition. CPU and CUDA do not silently fall back to each other.
The listener processes one generation at a time, with a 4096-token maximum
context, 512-token output cap, and cooperative generation deadline. A
cancelled client can discard its response; an already-running model kernel
cannot be interrupted by an HTTP disconnect. Actual model compatibility,
GPU hardware, licenses, and resource limits still require operator acceptance.


## Explicit epoch resume

Use `--save-resume-state --checkpoints /outputs/new-checkpoints` to produce
independently reviewable epoch checkpoints for the fixed AdamW profile.
The optional exact-state profile is limited to 100 million parameters,
1 GiB of optimizer/RNG tensors, the existing artifact budget and 15,000
tensors. The final manifest is published only after all hashes are recorded.
Ordinary larger weight-only checkpoints remain supported.

For resume, mount the approved checkpoint read-only with
`compose.training-resume.yaml`. Supply `--resume /inputs/resume` and
`--resume-manifest-sha256 <approved-digest>` in addition to the original
base model/data manifests, exact dataset digest and consent. Use the same
mode, label count, batch size, PyTorch/Transformers build and device identity;
select a total epoch count larger than the completed checkpoint epoch.
The total step budget includes prior completed steps; wall-clock limit is
per invocation. Use a new output and checkpoint directory.

The implementation verifies the artifact set and all digests, reconstructs
the deterministic epoch shuffle order, loads the approved weights, validates
the freshly constructed optimizer layout, restores only fixed AdamW
accumulators and Torch CPU/CUDA RNG states, then continues the next epoch.
No pickle, arbitrary optimizer objects or remote model code is executed.
Bitwise reproducibility across GPU drivers, kernels, hardware and other
runtime variations is not guaranteed. Checkpoint storage, memory pressure,
training quality, device compatibility and resume equivalence remain
unverified until explicitly accepted on the target hardware.

### Local token streaming

The Transformers listener accepts the same bounded OpenAI-compatible text
stream request as the pinned llama.cpp server, with explicit usage reporting.
A synchronous bounded TextStreamer emits finalized text fragments and then
the generated-token accounting. A failed socket write interrupts the
generation callback; no detached generation or automatic retry is created.
A running accelerator kernel cannot be forcibly interrupted by HTTP
disconnect. The Python core normalizes the two backends to caller-bound
delta/complete events and denies unsupported output modalities. No
external inference or GPU execution was performed.

### Approved training-to-inference handoff

Use the isolated `compose.model-promotion.yaml` workload or the standard
library `promote.py` utility to produce a new local inference bundle from
completed causal-LM training. The operator independently reviews model
quality, license, dataset rights and intended local use, and supplies an
approval JSON with exactly:

- training_manifest_sha256
- dataset_manifest_sha256
- model_id
- revision
- license (must match training record)
- license_review (reference to the independent review)
- approved_for_local_inference (true)

Pin the approval file digest and the completed training manifest digest.
Set the three THINKFRAME_PROMOTE_* mount paths to private local locations.
Run the promotion container explicitly with
`--training-dir /inputs/training --training-manifest-sha256 <digest>
--approval /inputs/approval.json --approval-sha256 <digest>
--output /outputs/new-model`. The output root must be writable by UID 65532.

The utility refuses checkpoints, incomplete training, classification output,
unexpected files, unsafe artifact types, remote-code metadata and mismatched
digests. It copies only the approved artifact set under a new model directory,
checks the basic causal/chat serving metadata, and publishes the serving
manifest last. The receipt binds the original training, dataset, base-model
and approval digests. Incomplete output must never be activated or reused.

For the separately authorized Transformers runtime, use the new
`model/` directory as THINKFRAME_TORCH_MODEL_DIR, the sibling
`model-manifest.json` as THINKFRAME_TORCH_MODEL_MANIFEST_PATH, and its printed
SHA-256 as THINKFRAME_TORCH_MODEL_MANIFEST_SHA256. Mount them read-only.
This is a source-level handoff, not automatic quality approval, GPU
compatibility proof, conversion to GGUF, model activation or deployment.

## Isolated speech device selection

The default speech profile remains CPU-only. For a dedicated NVIDIA deployment, overlay compose.speech-cuda.yaml and select a single GPU by ID, a 512–32768 MiB allocator ceiling and the precreated device lock file. The lock must refer to the same host inode used by any training or inference service on that device. The recognizer holds the lease until process exit and requires 256 MiB additional free space at admission. Use separate devices for concurrent resident models. Unavailable device, busy lease or insufficient memory fails closed. Network access, the model manifest, private WAV authorization and the worker's existing deadlines are unchanged. No model download or automatic CPU fallback occurs.

### GPU identity

An operator may set THINKFRAME_LOCAL_GPU_UUID for either local engine, THINKFRAME_SPEECH_GPU_UUID for speech and THINKFRAME_TRAIN_GPU_UUID for training. Use the full GPU- prefixed lowercase canonical UUID of a physical device. The CUDA overlays pass each pin as THINKFRAME_GPU_UUID to the corresponding isolated process. A configured pin requires a matching runtime device UUID before model loading. Unsupported UUID access, a different visible card and malformed pins prevent admission. Leave unset for deployments using only the existing device selector. Keep exactly one physical GPU visible through the NVIDIA container runtime. Do not rely on an in-process visibility mask. The pin neither partitions memory nor replaces the shared host inode lease.

### Partial fine-tuning

Use the optional training argument --last-blocks N with 1–8 final blocks and at least one frozen preceding block. Supported base architectures have exactly one PyTorch ModuleList at layers, h or encoder.layer. Shared parameters between frozen and selected blocks are refused. Embeddings and tied output projections stay frozen. Independent task heads train with the selected blocks. Without this option training uses the existing full profile.

Epoch manifests bind this choice to the approved input digests. Resume must request the same block count and match the optimizer layout and runtime. All existing whole-model parameter, checkpoint byte, device and execution ceilings still apply. Saved weights are complete models. A reviewer must independently approve the completed causal model manifest before promotion. Deploy compatible readers first.


### Reviewed promotion and rollback handoff

After creating and independently approving an immutable inference bundle, an
operator may prepare a **non-activating** selection with
`services/model-training/select_bundle.py`. It verifies both the presently
selected and target Transformers bundle, their exact approved model manifests,
safe serving metadata, the same digest-pinned registry and device. A rollback
selects an already retained approved prior bundle; it never recreates deleted
weights, trains again or modifies old manifests.

The independent selection approval JSON contains exactly
`operation` (`promote` or `rollback`), `current_manifest_sha256`,
`target_manifest_sha256`, `inventory_sha256`, `device`,
`device_identity` (`cpu` or the full canonical GPU UUID),
`approved_for_selection` (true) and a bounded printable `review_reference`.
Pin the approval file digest separately. The target cannot expand the
current registry workspace grant or maximum output in this handoff.

Prepare a new private directory (canonical absolute Linux paths, no shell
interpolation):

```sh
python services/model-training/select_bundle.py \
  --operation rollback \
  --current-bundle /srv/thinkframe/models/current \
  --current-sha256 <current-approved-manifest-digest> \
  --target-bundle /srv/thinkframe/models/previous \
  --target-sha256 <previous-approved-manifest-digest> \
  --inventory /srv/thinkframe/approved-inventory.json \
  --inventory-sha256 <approved-inventory-digest> \
  --approval /srv/thinkframe/selection-review.json \
  --approval-sha256 <selection-review-digest> \
  --device cpu --output /srv/thinkframe/reviewed-rollback
```

The handoff writes `selection.env` for the existing Transformers and registry
Compose overlays and publishes `selection-receipt.json` last, including the
environment digest, selected registry scope and explicit `activated:false`.
For CUDA supply `--device cuda --gpu-uuid <physical-GPU-UUID>`; keep the
separately approved allocator ceiling and shared device lock configuration.
Do not treat the generated file as an activation command. An operator must
check that the current selection is still current, independently authorize
the change, drain affected workers and restart compatible listeners/workers
together. Old bound jobs cannot be replayed against the new alias. A missing
receipt, changed inventory, model digest or device prevents selection. No
service restart, migration, training or hosted provider request occurs in
this utility. This is a local operator handoff, not a remote model marketplace
or dynamic multi-device load balancer.

### Inventory changes

Use the offline model-registry profile from `compose.model-registry.yaml`. Mount an immutable review directory at `/inputs` and a separate private output root writable by UID 65532 at `/outputs`. Supply the command arguments below to the profile. Use the independent digests of the current inventory and the review. For a first registration, pin an inventory with an empty profiles array.

```text
--operation register --inventory /inputs/inventory.json --inventory-sha256 <current-digest>
--review /inputs/review.json --review-sha256 <review-digest>
--bundle /inputs/bundle --output /outputs/new-revision
```

The reviewed JSON must contain exactly `operation`, `inventory_sha256`, `artifact_sha256`, `approved_for_inventory` set to true, `review_reference` and `profile`. Registration also requires `license_review`. A profile specifies name, revision, engine, digest, devices, max_output and workspaces as in the pinned local registry. For Transformers, supply the approved inference bundle and its manifest digest. For llama.cpp, supply a directory containing model.gguf and its file digest. Registration requires a new digest.

Omit the bundle for `restrict` and `retire`. Restrictions keep model identity and reduce at least one grant or the output ceiling. Retirement requires a null profile and removes one artifact. Retiring the last artifact produces an empty inventory. Keep the registry configured so the listener fails closed. An empty inventory does not authorize a legacy deployment.

Use a new output directory. Only a final inventory-receipt.json alongside inventory.json constitutes a handoff. Secure these files as workspace access records. Compare the prior digest with the current independently pinned inventory before operator rollout. Drain affected work, revoke old worker access and distribute the new pinned inventory and digest together. Never infer rollout from creation of a handoff. Historical artifacts and billing records remain untouched.


### Supervised CPU speech continuation

The CPU recognizer uses an isolated approved-model probe and one bounded inference process per request. Complete replies require confirmed process-group reaping; ambiguous release suppresses readiness. The existing caption contract retains its total440-second CPU envelope across generator, recognizer and optional codec. See [CPU speech lifecycle](../../docs/operations/SPEECH_PROCESS_LIFECYCLE.md) for exact limits and pending runtime acceptance. No model or service activation is implied.

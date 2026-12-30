# Native local inference

The C++ GGUF integrity guard runs before llama.cpp starts. The service uses a
fixed private loopback API, operator-approved read-only model/token files,
single inference slot, four CPU threads and a bounded context. CPU is the
default. With the CUDA overlay, explicitly choose one NVIDIA device, the
number of offloaded layers and the required free GPU memory in MiB. The
CUDA C++ guard uses the actual driver/runtime, device count, compute capability
and cudaMemGetInfo before startup; it fails closed if the approved capacity
is unavailable. This is admission, not a hard GPU memory partition. Reserve
the selected device exclusively or use an operator-managed hardware partition
where applicable. No silent CPU fallback; select the CPU profile explicitly
if GPU is unavailable. The model never falls back to a hosted provider.

The CPU image and CUDA build are distinct source configurations. Hardware
compatibility, exact VRAM fit and real inference acceptance require the
actual operator-provisioned model and NVIDIA host. No inference, GPU activation,
model downloads or verification was performed here.

### Registered device identity

Registry-enabled workers and listeners must be upgraded together. The wire model is `thinkframe-local-<artifact sha256>-llama-<device identity>` for GGUF or `thinkframe-local-<artifact sha256>-transformers-<device identity>` for the Transformers service. CPU identity is `cpu`. CUDA identity is the operator-pinned full physical `GPU-...` UUID, checked against the sole visible device. Registry-enabled CUDA requires a shared, existing host lock file mounted in every competing inference/training/speech workload for that device. Use the existing GPU lock overlay and admission limits; the lock is advisory for cooperative services, not a hardware partition. Drain running registered work before changing the artifact, inventory, engine or device. Retained bound work will not silently use a replacement route.

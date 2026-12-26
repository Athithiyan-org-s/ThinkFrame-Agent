# Optional polyglot artifact builds

The separate `manual-polyglot-artifacts.yml` workflow defines opt-in,
build-only packaging. It does not replace the existing CI, trigger on pushes,
inspect prior runs, explicitly execute a test suite, publish images, start
services, deploy, apply infrastructure, or run inference/training. No workflow
was dispatched by this implementation. Use only after the owner separately
authorizes runner usage and selects an exact source ref; select one component
and enter BUILD_ONLY. The manual workflow becomes available for dispatch under
GitHub's default-branch workflow availability rules.

Image builds cover Python core/web/maintenance, both Go gateway transports,
the Python gRPC bridge, Go dispatch, Rust tools, embeddings, llama.cpp CPU/CUDA,
and PyTorch/Transformers CPU/CUDA inference and training. They archive the
image locally and record the image ID, source SHA and SHA-256 checksums.
Large CUDA or Torch archives can exhaust hosted disk or storage quotas; build
only on a separately approved runner with sufficient capacity. No model data,
device GPU, API key or database connection is supplied. A CUDA compilation
is not a GPU execution or hardware acceptance.

Desktop builds produce unbundled executables on Linux, macOS and Windows,
with release signing/updater features disabled, and attach resolved npm/Cargo
lockfiles. Apple packages an unsigned iOS simulator application; Android
packages an unsigned release APK. API origins and account configuration are
not supplied. None is a store-ready distribution artifact. Base-image tags,
transitive package resolution, OS toolchain and platform dependencies still
require lock/digest reconciliation for fully reproducible release artifacts.

The infrastructure artifact contains tracked source files only. It does not
perform Terraform init/plan/apply or generate database migrations. Existing
automatic CI remains unchanged. The source/checksum records bind the archive
to the build input, not a signed supply-chain attestation; independent
security scanning, signing, device/GPU checks and integrated release approval
remain separate gates.

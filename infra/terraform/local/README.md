# Terraform local environment

This is real Docker resource configuration for development/staging, not a cloud hosting decision. A distinct Linux VM/daemon and local Supabase project are required per environment because the application and its internal services use fixed host-loopback ports. Select a matching Terraform workspace, provide immutable image digests and a public key, and review a saved plan. Do not apply or start services without explicit owner approval. No production environment, cloud account, public port, privileged credential or paid service is provisioned by the source.

Optional Redis and tools containers have no network and mount only their dedicated socket directories. Provision mode-0700 directories for UID 65532 and approved matching images. Metrics read only a mounted token file. No file contents or privileged secrets are interpolated into Terraform state. Protect state and plans outside Git. Supabase lifecycle, remote infrastructure, image signing, state-backend selection and cloud network/firewall provisioning require a separate hosting decision. This module was not initialized, planned or applied.

## Optional service graph

The HCL module now supports explicit CPU local model selection (GGUF or
Transformers), durable local runs and LangGraph, semantic embeddings and
knowledge ingestion, pure-tool workflows and schedules, exact-content
approval, and private mTLS gRPC. Enable only the needed options. Supply
immutable image digests under their exact service names: local-model,
local-worker, workflow-worker, embeddings, knowledge-worker, grpc-bridge.
Select the appropriate core/worker images with Redis and LangGraph extras
when those options are enabled, and a gRPC-enabled gateway when grpc_tls
is configured. Set `workflow_langgraph = true` only with `enable_workflows`
and an approved workflow-worker image built with `INCLUDE_LANGGRAPH=true`.
This option is independent of the local model's LangGraph flag; PostgreSQL
continues to own workflow checkpoints and dispatch. Do not mix a GGUF image with a torch model configuration.
Explicit CUDA placement is available through the accelerator map and the
matching Compose overlays for separately approved NVIDIA hosts.

Use worker_secret_files entries for each selected worker. The file must be
readable only by the appropriate service identity and contain its service-role
JWT; the public core, web and gateway receive no worker secret mount.
Do not put token contents, DSNs or hosted provider credentials in tfvars.
Apply/start still requires a separate owner decision, dedicated local Docker
host, pre-provisioned Supabase and model artifacts. Startup order is not a
readiness guarantee; allow the explicitly selected services to become ready
before submitting work. No Terraform initialization, plan, apply, image
build, deployment or runtime verification was performed.

## Official Next.js application and retained compatibility

Next.js is the default official application. Supply the approved immutable
`images.browser` built from `apps/web/Dockerfile`. Its build-time public Supabase
origin/key and application origin must match this environment. The default
application origin is `http://127.0.0.1:3010`; the optional TLS edge changes that
public origin to the configured loopback HTTPS name on port9443. Python Core
remains authoritative for domain and intelligence operations, through the fixed
`PYTHON_CORE_URL`. Next receives only public configuration and feature switches;
worker, provider, training and metrics credentials remain outside its container.

`enable_browser` defaults to true. Setting it false is an explicit headless
configuration and does not start another frontend. The retained Python
compatibility client requires `enable_python_web_compat=true` plus its separate
`images.web` from `apps/core-api/Dockerfile.public-web`. It listens on loopback8010.
Its resource key remains `web` and the Next resource remains `browser`, preserving
the existing resource identities; there is no implicit state remapping or image
substitution. An existing configuration with only a Python web image now fails
closed until the owner selects the approved Next image or explicitly retains
compatibility. Review a future authorized plan before applying this changed
default to existing state. No state, container or live service was changed here.

The `preview.web` output always identifies the official Next application or null
for a headless profile. `preview.python_compatibility` and the corresponding
standalone output identify a separately selected compatibility surface. Manual
invitation links use the selected official origin when enabled, otherwise the
explicit compatibility origin. Invitations require workspace writes and an
actual selected frontend. The default `start_services=false` remains unchanged.

Both clients use caller-authorized reads and explicitly selected workspace,
avatar, invitation, media, speech and training feature switches. Local invitation
preview sends no email. Hosted inference remains disabled in this local profile.

### Speech profile

The optional speech object configures one disposable workspace UUID, approved model manifest SHA-256, model directory, manifest file and dedicated private socket directory. Supply speech-worker and speech-recognizer image digests. The worker uses the core image with Redis support and a worker_secret_files entry named speech-worker. The recognizer uses the isolated CPU inference image with speech.py. The socket directory must be empty at first start, owned by 65532 and isolated from secrets and other services. Configure workflows, tools and the existing private media storage migration before use. See the private speech activation section of the integration record. Worker metrics use the existing secret file on loopback port 8065.

### Private media and Research Studio

Set media_storage to true alongside tools and workflows to use private media without a speech model. The speech profile includes media. The official Next application and any explicitly retained Python client receive the storage setting. Use only a disposable Supabase project with private Storage policies.

The citation_workspaces map accepts independent crossref and datacite entries. Each value is one lower-case workspace UUID. Enable these only after the corresponding journal migrations and outbound network and provider terms approval. Each lookup still needs a fresh user grant.

For loopback HTTPS configure enable_browser, the browser-edge image digest and browser_tls. Use a dedicated name such as studio.localhost resolving to 127.0.0.1. Supply absolute host paths for infra/edge/local-browser.cfg and a trusted certificate chain plus private key for that name in one restricted PEM file. The browser image must be built for the exact HTTPS origin on port 9443. Register the corresponding Supabase redirect URLs. Port 3010 is the private upstream. Keep both listeners loopback-only. The production edge configuration binds differently and is unsuitable for this profile.

The optional orcid object needs the separate identity migration, an approved broker login and the registered client ID. Supply dedicated client_secret_file, broker_dsn_file and cursor_secret_file references readable only by the intended service identity. The cursor secret must be 43–128 URL-safe random characters and signs actor-, workspace-, identity-revision- and public-snapshot-bound pagination cursors with a 15-minute lifetime. Each issued cursor is recorded as a one-use digest in the private database. Register the browser origin plus /api/ai/orcid/callback exactly. If the identity service does not accept a local callback, leave orcid unset. The browser and gRPC bridge receive enable flags only. No client secrets are compiled into images. Disable the integration before withdrawing the credentials. Preserve identity history and existing data.

The optional `gemini_objective_plan_ledger` flag is false by default. Enable it only after applying `20261214013000_gemini_objective_plans.sql` through the authorized migration workflow. It stores validated plan revisions separately from planner responses; `durable_jobs` remains the sole execution ledger. It does not relax one-in-flight admission or child consent.

### External artifact consumer

The artifact_delivery object is disabled by default. Activation requires prior authorization for the external destination, local studios, enable_approvals, the artifact-delivery immutable image and the 20261213135000 schema. Configure one workspace UUID, hostname and globally routable pinned IPv4. The worker rejects non-global and multicast addresses. Restrict host egress to the approved database and destination. Provision a dedicated thinkframe_delivery_login role with membership in thinkframe_delivery and a certificate-valid database hostname. Supply its URL in dsn_file and an independent random ASCII signing secret of at least 32 bytes in signing_key_file. The application receives neither secret.

Provision the matching private destination separately. A saved artifact requires exact content review by a different administrator and a subsequent release by the author. The receiver should deduplicate Idempotency-Key and validate the timestamp and HMAC over timestamp, a dot, the delivery ID, a dot and the raw JSON bytes. A 2xx response only records HTTP acceptance. Do not replay a sending or unknown attempt. Revoke pending approvals and stop new author releases before retiring this worker. An existing network request cannot be recalled.

The optional `gemini_parallel_siblings` flag is false by default. Setting it only exposes the two-sibling objective path; admission additionally requires a live operator-configured sibling policy, all five Gemini effect-capacity scopes and separate consent for each exact child. Keep it disabled until migrations `20261214018000` and `20261214020000` have been accepted in a disposable environment and the operator policy is independently configured. Normal hosted execution remains one-in-flight. No hosted migration or activation was performed.

### Dedicated GPU placement

Leave `accelerators` empty for CPU. On a separately approved Linux host with the NVIDIA container runtime registered as `nvidia`, map a selected service name (`local-model`, `neural-generator`, `speech-recognizer` or `training-supervisor`) to the approved full physical `uuid`, `memory_mib` and `lock_file`. Use a pre-existing, read-only regular file named after the UUID with suffix `.lock`. Use the same inode in all external workloads on that device. The module requires a different physical GPU per resident service. Supply immutable CUDA images and independently reviewed device-compatible artifact manifests. GGUF requires explicit positive `layers`. Other models use zero. The runtime limits visibility and the workloads check the device UUID. Memory admission and cooperative process locks provide no hardware VRAM partition. No host setup, runtime registration or activation is automatic.

Offline CUDA training requires the additional Compose training lock overlay and a full physical UUID. New optimizer checkpoints include the UUID and memory ceiling in runtime identity. Earlier CUDA checkpoints without this identity require independent review before any new training. CPU operation is unchanged.

### Managed training source profile

`training` is optional and defaults to null. It selects the existing durable
training broker and an isolated supervisor; it never activates a trained model.
Supply approved immutable image digests named `training-worker` and
`training-supervisor`, an independent `worker_secret_files["training-worker"]`,
and the exact training registry file and its SHA-256. The registry contains at
most sixteen independently reviewed actor/workspace profiles. See
[MANAGED_TRAINING.md](../../../docs/migration/MANAGED_TRAINING.md).

The `profiles`, `socket_dir` and `outputs` entries must be separate pre-existing
private absolute directories for UID65532. Profiles and the inventory are
mounted read-only; only the no-network supervisor can write output and socket
state. The broker has its own database credential and reads the supervisor
socket. Secret values never enter Terraform state. `memory_mib` bounds host
memory from512 through32768MiB, and `storage_bytes` bounds retained trainer
files from1MiB through128GiB. The supervisor reserves profile storage against
this shared root budget and observes actual space; an operator filesystem
quota remains a separate host control. Container CPU time is bounded to four
cores using the provider's documented `cpu_period`/`cpu_quota` settings. See the
[Docker container resource schema](https://registry.terraform.io/providers/kreuzwerker/docker/latest/docs/resources/container).

CPU is the default. A separately selected `training-supervisor` accelerator
publishes the exact UUID and explicit GPU memory ceiling, using the same
pre-existing physical-device lock inode. The profile must fit that ceiling;
allocation is cooperative and does not establish hardware VRAM partitioning.
Private worker metrics use port8068 and the existing operator scrape token.
Training profiles are excluded from inference candidate lists. Keep the exact
registry, input versions and output root while any attempt or retention hold is
unsettled; missing storage never establishes that an execution did not happen.
No Terraform initialization, plan, apply, build, activation or runtime acceptance
was performed for this source addition.


### Reviewed semantic embedding artifacts

The optional `semantic_model` now requires `directory`, the exact40-character
`revision`, a separate read-only `manifest_file` and its independently reviewed
`manifest_sha256`. The local service attests the complete approved file inventory,
supported module graph and pinned runtime before loading. Core and the knowledge
worker receive the nonsecret digest; only the isolated embedding service receives
the file and model mount. No operator credential or model file enters the browser.

A model directory name alone no longer establishes an embedding identity.
Previously stored vectors are retained. A separately authorized reindex selects
the new artifact-bound version; rollback requires explicitly choosing a previously
approved manifest and reindexing, without rewriting original source text. Missing,
changed, undeclared or unsafe artifact content prevents new semantic work.
No model is downloaded, activated or attested by this source change.

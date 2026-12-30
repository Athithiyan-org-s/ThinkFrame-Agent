# Bounded semantic embedding processes

## Implemented source

The private embedding service now runs its approved model in one bounded CPU
child process per request. Its asynchronous HTTP parent imports no Torch model,
holds the single admission slot until process-group release is confirmed, and
returns the existing025 evidence only after cleanup. No queue, authorization
service, provider, migration or model artifact is added.

Startup performs one bounded attestation probe and reaps it. Every subsequent
request starts a fresh isolated exec child, rechecks the approved artifact and
runtime identity, measures complete input with the loaded tokenizer, computes the
existing exact vector batch, emits bounded IPC and exits. Model reload cost is
therefore part of every request; a startup health response does not mean a
resident cached model or guaranteed execution capacity.

## Process and cancellation boundary

The child uses an allowlisted environment without service credentials, proxy
settings, Python import overrides or hub tokens. It applies parent-death SIGKILL,
no-new-privileges, zero core/file output, descriptor/CPU/address-space limits and
CPU-only fixed two-thread computation before ML imports. Model and manifest paths
remain operator-controlled read-only inputs. No artifact is downloaded.

The Linux parent becomes a child subreaper, starts the child in a new process
group and monitors caller disconnect, shutdown, deadlines and IPC identity.
Cancellation kills the process group and reaps it before releasing admission.
Uncertain creation, surviving descendants or interrupted cleanup make the
supervisor unavailable until an operator restart; they do not admit replacement
work on an assumed released slot.

The HTTP input is limited before JSON parsing. Input and result frames each have
a512KiB ceiling; the ready frame has a1KiB ceiling. A complete child result without
confirmed process release is not published. Existing source/actor/workspace/job/
lease bindings, vector digests,025 database publication and durable cancellation
remain unchanged.

## Configuration

| Environment suffix after `THINKFRAME_EMBEDDING_` | Default | Allowed range |
| --- | --- | --- |
| `STARTUP_SECONDS` | 20 | 5–30 |
| `REQUEST_SECONDS` | 25 | 5–30 |
| `CPU_SECONDS` | 120 | 10–180 |
| `MEMORY_MIB` | 3584 | 1024–4096 |

Startup plus request ceilings must total at most50 seconds. Process creation and
reaping have separate five-second bounds; HTTP body intake has a five-second
bound. The private client has a60-second total request deadline and can cancel
earlier than the supervisor's combined worst-case bounds. Such cancellation still
retains the server slot until confirmed release. CPU seconds and address space
are hard process limits, not measured hardware utilization or an objective usage
receipt.

The Compose/Terraform service uses a4GiB container resident limit, two CPU quota,
64 process slots,128MiB temporary filesystem and one explicit Uvicorn worker.
The launcher accepts only Linux/WSL for supervised semantic computation and
forwards only the bounded configuration. The image includes the two new process
modules; one-worker and shutdown arguments are explicit. Service images, actual
approved artifacts and activation still require their existing external choices.

## Selected request deadlines

| Existing operation | Core bound | Go/gRPC, Next/Python web and native bound |
| --- | --- | --- |
| Knowledge search with method `vector` | 70s | 80s |
| Gemini context preview/submit with a nonempty vector document query | 70s | 80s |
| Local durable submit with document context | 90s | 100s |

Other operations keep their existing deadlines. Current knowledge entitlement
and workspace membership are checked before vector computation. Context transfer,
prompt review, count evidence, reservation and inference consent remain separate
contracts. No transport timeout retries an uncertain write.

Next.js also recognizes its approved local HTTPS loopback/one-label localhost
frontend for semantic UI availability. Core and Supabase origins retain the
existing explicit HTTP-loopback constraints; this does not enable semantic
execution against a hosted database. The Next knowledge route now propagates
caller cancellation along with its selected deadline.

## Affected source

- `apps/core-api/semantic_process.py`, `semantic_compute.py`,
  `semantic_service.py` and `semantic_embeddings.py`.
- Existing knowledge, local-run, local-context and Gemini-context APIs;
  `apps/core-api/grpc_bridge.py` and `python_web.py`.
- `services/api-gateway/gateway.go` and the existing Next knowledge/local/Gemini
  routes and semantic UI availability adapter.
- Existing Swift, Kotlin and Rust-owned native request adapters.
- `apps/core-api/Dockerfile.semantic`, `compose.yaml`, local Terraform definitions,
  `scripts/runtime_profiles.py`, `scripts/start_thinkframe.py` and `.env.example`.

This source unit is implemented. Runtime acceptance, approved artifact
availability, external activation and production deployment remain pending.
No tests, builds, lint/format/type checks, browser/database validation, migration
replay, manual CI action, process startup or model activation was performed.
The next independent units are streamed PCM captions026 and graph outcome/
recovery corrections027; broad phase/AAI/stack completion is not asserted.

## Semantic in-flight source fencing and shutdown · 2026-12-15

The existing semantic worker now uses the current fenced knowledge-ingest read before computation, every five seconds during the bounded private embedding request, and again before atomic publication. A changed source or unavailable authority cancels the pending HTTP computation and suppresses publication; an unavailable authority leaves the lease for durable recovery rather than immediately retrying a possibly revoked operation. The concurrent guard takes precedence over a completed response. Semantic worker shutdown disconnects active private requests without treating coroutine cancellation as native process release. The existing single-slot process supervisor still owns hard termination, confirmed reaping and conservative retention when release is uncertain. Existing024/025 source, artifact, vector and atomic publication contracts remain authoritative; no new migration, ledger or execution grant is introduced. Applies to Phase12/17, AAI-06/07/09 and S5/S6. Source paths: `apps/core-api/knowledge_worker.py`, `apps/core-api/semantic_worker.py`. Runtime acceptance remains pending. No prohibited validation, CI activity, model activation or production operation was performed.

Entitlement recovery is independently confirmed at remote `2d0c9a32fbdcf46c9154da9985dc4c8171015d22` (parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`); both Python blobs exactly match prepared `5bbf72688c5699e587cc6305621d2d922b6513ae`. Native audit, backup/recovery, semantic process containment and forward024/025 are retained. Streamed PCM026 and controller outcome/recovery027 remain separate concurrent continuation units. Broad phase, AAI and stack completion is not asserted.

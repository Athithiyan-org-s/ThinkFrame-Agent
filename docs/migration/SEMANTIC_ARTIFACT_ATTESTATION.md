# Artifact-bound semantic retrieval

Date: 2026-12-15. AAI-06/08/09, Phases12/17/21, S5-03/S5-04 and S8-01/S8-02.
Source implementation is distinct from artifact approval and runtime acceptance.

## Corrected source gap

The existing CPU embedding service previously trusted a local directory named
by a forty-character revision. Different artifact bytes could therefore receive
the same pgvector version tag. This unit retains that service, the existing
knowledge worker, source/chunk ledgers and pgvector search, and adds an independent
operator-reviewed artifact manifest. No model is downloaded or activated.

The configured `AI_EMBEDDING_MODEL_MANIFEST_SHA256` pins the exact manifest bytes.
The separate `AI_EMBEDDING_MODEL_MANIFEST_FILE` lists every approved file with
its relative path, exact byte length and SHA-256, alongside model revision,
runtime versions, embedding dimension, context ceiling and review/license
reference. The model directory remains revision-named and read-only. The
manifest is outside that directory, is independently mounted read-only and is
never supplied by an application caller or model-generated plan.

The manifest is bounded to128KiB,128 files and2GiB of model artifacts. The loader
rejects symlinks, hard-linked artifacts, unexpected files/directories, custom
module imports, unsafe dense activations, pickle/bin fallback weights and
unsupported configurations. Safetensors headers and byte ranges are bounded
before library loading. Every approved file is hashed before loading; manifest
bytes and file/directory identities are fenced around later requests. Restart
and a separately reviewed manifest are required to select changed artifacts.

## Supported execution contract

The supported approved model remains EmbeddingGemma300m on CPU with256-dimensional
normalized output and a2048-token ceiling. Its explicit built-in Transformer,
Pooling, Dense, Dense and Normalize path is allowlisted. The service loads only
local files with remote/custom code disabled. The four runtime versions remain
pinned, including safetensors0.6.2. The official
[EmbeddingGemma architecture and usage](https://huggingface.co/blog/embeddinggemma)
describes the encoder, mean pooling, two dense layers and supported output
truncation; this does not establish approval of any particular local artifact.

The request binds the exact model revision, artifact manifest, query/document
kind and serialized input. Document requests additionally bind job, workspace,
actor, source document/revision, worker identity and fence. The service measures
the complete reviewed-prefix input with the loaded tokenizer before encoding;
an oversized input is refused rather than silently truncated. The response
binds per-text hashes, request digest, float32 vector digest, actual input-token
counts and a timestamp. Python consumers independently confirm these bindings.
No private text is added to the durable evidence record.

The new pgvector version is `egemma256v2:<manifest-sha256>`. Historical vectors
are not relabeled or overwritten by migration. A separately requested reindex
writes the approved artifact version through the current fenced worker. New
queries select only that exact version. Rollback selects a previously reviewed
manifest and requests reindex; source text/revisions remain immutable. Missing
manifest configuration blocks new semantic work instead of selecting a fallback.

Prepared `20261215002500_semantic_artifact_attestation.sql` validates and commits
exact evidence with vectors through the existing durable job and ingest
functions. The old unattested semantic completion entrypoint cannot publish new
results after this migration. Offline synthetic ingestion retains its distinct
version and authorization boundary. Current membership and the knowledge
execution entitlement are checked before query embedding, not only during
subsequent RLS retrieval.

## Infrastructure and operator handoff

Compose, the local launcher and Terraform share the manifest digest between Core,
the knowledge worker and the existing embedding service. Only the service gets
the model and manifest files. The client-facing application receives no artifact
file or worker credential. Compose and Terraform bound the embedding container
to4GiB memory and four CPU cores; thread defaults are also bounded. These resource
ceilings do not prove wall-time cancellation or hardware utilization.

`apps/core-api/semantic-artifact.example.json` is intentionally nonactivating:
approval is false, sizes and hashes are placeholders and required identifiers
are invalid until replaced with actual reviewed evidence. It is not a complete
artifact inventory; an operator must review and list every allowed local file.
The example is not copied into a runtime image as an approved manifest.

The local TLS invitation preview also retains the configured official HTTPS
loopback frontend, while requiring a loopback database. Required real email
delivery and hosted origin restrictions remain separate. No invitation was
issued or sent.

## Source paths and continuation

- `semantic_artifacts.py`: safe local artifact inventory and attestation.
- `semantic_embeddings.py` and `semantic_service.py`: exact request/evidence and
  independent client verification over the existing fixed private service.
- `knowledge_worker.py`, `semantic_worker.py` and `knowledge_api.py`: existing
  durable ingest completion and pre-embedding workspace policy.
- Forward migration025, semantic Docker/context and pinned requirements.
- Existing Compose, launcher, Terraform semantic configuration and env examples.
- `invitation_service.py`: local TLS preview origin correction.

The preceding knowledge024 unit is confirmed at remote
`b012fa8c65c7cbc70b74426d2d417cc1fd879a8e`, tree
`5dd3a3c54caf56a5188ecee314214461f5c2eddf`, equivalent to preserved local checkpoint
`cdca0aa4f5ac1ac888475b8f2bb529413bc5e905`. All earlier migration SQL and reserved
staging identities remain unchanged.

Source implemented: this artifact identity and publication contract. Source
incomplete: bounded hard process cancellation for the embedding service and
other remaining phase/AAI/stack requirements under reconciliation. External
artifact/license review, runtime acceptance, activation and production deployment
remain separate pending statuses. No model download, verification build, test,
lint, formatting/type check, browser/database validation, migration replay,
manual CI, hosted migration or production operation occurred.

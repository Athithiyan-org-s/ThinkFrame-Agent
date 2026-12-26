# Knowledge and memory migration

The Python ingestion module accepts UTF-8 plain text and Markdown, up to
256 KiB per document. Chunk citations identify a document UUID, SHA-256 of
the original bytes, an ordinal, and a half-open character range in the
decoded source. The Python code preserves original line endings and text.
HTML embedded in Markdown remains literal untrusted content. Renderers must
escape it.

The offline embedding algorithm hashes case-folded word tokens into a signed
256-dimensional vector. Its version is offline-hashed-terms-v1. It is a
deterministic verification fixture. No external transport or automatic
production selection is configured.

Run the ingestion checks from apps/core-api with
`python -m unittest discover -s tests -p test_knowledge_ingestion.py`.
They cover original-byte provenance, Unicode offsets, size bounds, invalid
encodings, control characters, literal instruction handling and embedding
stability.

The application route, durable ingestion jobs, tenant-scoped pgvector
retrieval, authenticated memory controls, chat and agent integration, and
deletion/retention verification are outstanding. This commit introduces
no production entry point. Rolling back this slice requires reverting the
module, its package entries and tests.

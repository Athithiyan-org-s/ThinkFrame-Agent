# ThinkFrame AI provider and model strategy

Status: Owner-approved Phase 06 Gemini-only BYOK. See [ADR-008](../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [active Phase 06 implementation roadmap](../requirements/ai-model-integration/10-implementation-roadmap.md).

Python owns the normalized provider gateway. The authenticated user supplies their own Gemini API key; validate connection and ownership server-side, use an encrypted Vault reference, enforce least-privilege resolution, rotation/revocation and redacted status. Never expose raw keys or fall back to a global or another tenant's key.

Discover only models available under the user's authorized connection; independently verify free-only eligibility, terms, capabilities and quotas. Unknown or paid routes fail closed. No 200+ model count, aggregator, other hosted provider or arbitrary cloud endpoint. Preserve earlier adapters as disabled references. Local llama.cpp/PyTorch inference in Phase 17 is a distinct explicit route. Other cloud providers and changes to strict-free policy require owner approval; no real dispatch or deployment is authorized by documentation.

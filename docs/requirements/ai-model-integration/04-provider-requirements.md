# 04 — Provider Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Candidate provider set

The following are candidates for adapter evaluation, not a guarantee of free hosted inference or universal modality support:

| Provider / service               | Integration mode | Evaluation focus                                        |
| -------------------------------- | ---------------- | ------------------------------------------------------- |
| OpenRouter                       | Unified gateway  | Explicit free model variants, limits, endpoint pricing  |
| Hugging Face Inference Providers | Unified gateway  | Provider-specific billing and free credits/allowances   |
| Google Gemini API                | Direct           | Model/project quotas, free-tier eligibility, data terms |
| Groq                             | Direct           | Model availability, rate limits, supported modalities   |
| Cloudflare Workers AI            | Direct           | Account allocation, Neurons, model-specific tasks       |
| NVIDIA NIM / API Catalog         | Direct           | Trial vs ongoing free access, model endpoint terms      |
| SambaNova Cloud                  | Direct           | Account eligibility, current free allowance             |
| Cohere                           | Direct           | Trial/developer limits, embedding/reranking access      |
| Z.ai                             | Direct           | Current API pricing, quota and model availability       |
| SiliconFlow                      | Direct           | Free quota status, endpoint/model pricing               |

Provider selection MAY change based on current official terms and engineering validation.

## Provider onboarding requirements

- PR-001: Record official API documentation and pricing/terms evidence.
- PR-002: Verify the exact API endpoint and model ID.
- PR-003: Verify whether a payment method is required and whether paid overages can be disabled.
- PR-004: Record free-tier quota, reset period, regional/account restrictions and concurrency limits when published.
- PR-005: Record commercial-use rights and provider data handling terms.
- PR-006: Verify each modality independently; do not infer image/audio/video support from a provider's general model catalogue.
- PR-007: Run adapter contract tests and a bounded, non-sensitive smoke test before enabling production routing.
- PR-008: Provide credential rotation and provider disable controls.
- PR-009: Revalidate pricing/access on a schedule and on relevant provider change signals.
- PR-010: When free eligibility cannot be established, classify the endpoint as unknown and block strict-free execution.

## Provider-specific isolation

Each adapter MUST own authentication format, base URL, request/response mapping, streaming parsing, error normalization, usage extraction and quota interpretation. Shared gateway code MUST NOT contain provider-specific assumptions.

## No implied guarantees

A provider name in this document is a candidate integration only. It does not mean that all of its models, features or API calls are free. Provider quotas and free terms can change without notice; implementation MUST use current official evidence.

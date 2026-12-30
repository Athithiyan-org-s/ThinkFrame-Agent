# 01 — Business Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## BR-01 — Zero paid API usage

The platform MUST prevent application-initiated AI inference from creating paid API charges. A free tier with quota limits is acceptable; paid overages, paid fallbacks and automatic upgrades are not.

## BR-02 — Broad model catalogue

The platform MUST support a registry of at least 200 distinct model records, with provider-specific identifiers and capability metadata. A separate verified count MUST report how many hosted models are actually callable under qualifying free access.

## BR-03 — Multiple integration modes

The platform MUST support both unified model gateways and direct provider APIs through a common internal interface.

## BR-04 — Multimodal coverage

The platform MUST provide capability-aware integration paths for chat, coding, reasoning, image generation, audio/voice, embeddings and video, while clearly indicating unsupported or unavailable provider/model combinations.

## BR-05 — Resilience

The platform SHOULD route around temporary provider outages and quota exhaustion using compatible, verified free alternatives.

## BR-06 — Transparent availability

Users and administrators MUST be able to distinguish active, degraded, quota-exhausted, disabled, unverified, trial, local and paid-only models.

## BR-07 — Privacy-aware provider use

The platform MUST make provider data handling, retention and training terms discoverable to administrators and MUST NOT imply that all free providers offer equivalent privacy.

## BR-08 — Operational control

Administrators MUST be able to enable/disable providers and models, rotate credentials, inspect quotas and review integration health without exposing secrets to end users.

## BR-09 — No misleading claims

Product UI, documentation and metrics MUST distinguish registry size, verified hosted-free count, limited free-tier count, trial-only count and local model count.

## BR-10 — Repository alignment

Implementation MUST reuse the existing AI Agent architecture, Supabase patterns, authentication model, testing conventions and CI workflows. It MUST NOT duplicate existing services or bypass existing phase exit criteria.

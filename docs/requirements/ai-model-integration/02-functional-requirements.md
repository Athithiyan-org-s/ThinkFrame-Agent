# 02 — Functional Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Provider and gateway

- FR-001: The system MUST implement a provider adapter contract for model discovery, capability metadata, health checks, request execution and normalized responses.
- FR-002: The system MUST support unified gateway adapters and direct provider adapters.
- FR-003: Each adapter MUST declare the operations and modalities it actually supports.
- FR-004: Provider-specific errors MUST be normalized without leaking credentials or sensitive payloads.
- FR-005: Streaming, cancellation, timeouts and usage reporting MUST be supported where the upstream API supports them.

## Model catalogue

- FR-010: The system MUST store at least 200 distinct model records.
- FR-011: Models MUST be searchable and filterable by provider, capability, access class and availability.
- FR-012: Each record MUST distinguish hosted free, limited free, trial, local, paid and unknown access.
- FR-013: The system MUST maintain evidence URL, verification timestamp and verification status for free eligibility.
- FR-014: Stale or revoked eligibility MUST cause a model to be excluded from strict-free routing.

## Capabilities

- FR-020: Chat and general text generation MUST be supported.
- FR-021: Coding and reasoning MUST be represented as capability metadata and routed to compatible models.
- FR-022: Image generation MUST be supported only for endpoints verified to produce images.
- FR-023: Audio input/transcription and audio output/speech synthesis MUST be represented separately.
- FR-024: Embedding and reranking MUST be separate capabilities; embedding dimensions and similarity metadata MUST be retained where available.
- FR-025: Video understanding/input and video generation/output MUST be separate capabilities.
- FR-026: Unsupported modalities MUST return explicit capability errors and MUST NOT be routed to text-only endpoints.

## Routing and fallback

- FR-030: Requests MUST support explicit model selection and automatic capability-based selection.
- FR-031: Automatic routing MUST filter candidates by free eligibility, quota, capability, account configuration and health.
- FR-032: Fallback MUST only select a semantically and technically compatible model with verified free eligibility.
- FR-033: If no eligible route remains, the gateway MUST return `FREE_CAPACITY_EXHAUSTED` or another documented non-billing error.
- FR-034: Paid, trial-only, unknown and disabled models MUST be blocked by the strict-free policy.
- FR-035: The gateway MUST record selected provider/model, fallback attempts, latency and normalized outcome.

## Quotas and administration

- FR-040: The system MUST track user, provider, model and capability-level limits.
- FR-041: Quota reservation and reconciliation MUST be concurrency-safe.
- FR-042: Administrators MUST be able to manage provider enablement and credentials through authorized server-side workflows.
- FR-043: The system MUST expose operational health, quota state and verification status without disclosing secrets.

## Discovery

- FR-050: A scheduled process SHOULD refresh provider catalogues and eligibility evidence.
- FR-051: Discovery MUST NOT automatically classify a newly discovered model as free without verifiable pricing/access evidence.
- FR-052: Discovery failures MUST preserve last-known evidence but mark freshness/verification state accurately.

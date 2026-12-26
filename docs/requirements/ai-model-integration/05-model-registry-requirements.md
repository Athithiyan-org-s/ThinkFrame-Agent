# 05 — Model Registry Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Registry scale and counting

- MR-001: Maintain at least 200 distinct normalized model records.
- MR-002: Report total registered models separately from verified hosted-free models.
- MR-003: Only individually verified, callable hosted endpoints that satisfy the strict-free policy count toward the hosted-free target.
- MR-004: Trial-only, paid, unknown and local-only records MUST NOT count toward the hosted-free total.
- MR-005: A provider catalogue entry without a verified callable endpoint MUST NOT count as an active model.

## Required model fields

Each model record MUST include:

- Stable internal ID and unique provider/model key.
- Provider ID and exact upstream model identifier.
- Display name, description and model family where known.
- Capability list with input/output modality distinction.
- Access class: permanent-free, limited-free, trial, local, paid or unknown.
- Strict-free eligibility boolean derived by policy, not manually trusted.
- Pricing/access evidence URL, evidence timestamp and verifier/status.
- Payment-method requirement and account/region restrictions where known.
- Commercial-use status: allowed, disallowed or unknown.
- Published rate/quota metadata with units and reset period.
- Context window, input/output limits and embedding dimensions where available.
- Operational status, last successful health check and last verification time.

## Suggested TypeScript shape

```ts
type AccessClass =
  | 'permanent_free'
  | 'limited_free'
  | 'trial'
  | 'local'
  | 'paid'
  | 'unknown';

type Capability =
  | 'chat'
  | 'coding'
  | 'reasoning'
  | 'vision'
  | 'image_generation'
  | 'audio_input'
  | 'audio_output'
  | 'embeddings'
  | 'reranking'
  | 'video_input'
  | 'video_generation';

interface ModelRegistryEntry {
  id: string;
  providerId: string;
  providerModelId: string;
  displayName: string;
  capabilities: Capability[];
  accessClass: AccessClass;
  freeEligibility: {
    eligible: boolean;
    evidenceUrl: string | null;
    verifiedAt: string | null;
    verificationStatus: 'verified' | 'stale' | 'failed' | 'unknown';
  };
  commercialUse: 'allowed' | 'disallowed' | 'unknown';
  paymentMethodRequired: boolean | 'unknown';
  quota: Record<string, unknown> | null;
  limits: Record<string, unknown> | null;
  status: 'active' | 'degraded' | 'disabled';
}
```

## Eligibility derivation

Strict-free eligibility MUST require all applicable checks: supported account configuration, qualifying free access, non-expired evidence, available quota, allowed endpoint pricing and active status. Unknown data MUST resolve to ineligible.

## Lifecycle

Discovery, verification, enablement, degradation, quota exhaustion, deprecation and removal MUST be auditable. Stale entries MUST be excluded from automatic strict-free routing until reverified.

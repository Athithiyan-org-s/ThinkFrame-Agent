# AI Model Integration — Scope and Requirements

**Current status:** Gemini-only Phase 06 scope approved by the owner under [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md).  
**Active implementation:** [Phase 06 prompt](../../prompts/PHASES-00-07.md) and the [revised roadmap](10-implementation-roadmap.md).  
**Historical issue:** [#2 — Integrate 200+ Free AI Models](https://github.com/Athithiyan-org-s/AI-Agent/issues/2) is no longer an active Phase 06 implementation or acceptance target. Its issue history is preserved; this documentation change does not close or edit the issue.

## Active scope

- Google Gemini is the only provider required in Phase 06, initially with one selected eligible text-generation model.
- Authenticated users provide their own Gemini API key (BYOK) through a secure connection flow. Keys are encrypted, tenant-bound, revocable and never shared implicitly.
- Strict free-only enforcement, quota checks, secure streaming, health/recovery, usage and automated acceptance remain mandatory.
- No numerical model-count target, additional provider integration or cross-provider fallback is required.

The earlier bulk-model plan and multi-provider requirements are superseded for Phase 06. Existing code and historical records are retained; any future provider expansion requires a new owner-approved scope. The Phase 06 prompts, documents 09 and 10 below and applicable security controls are the active requirements. Documents 01–08 are retained as historical design references, not additional mandatory expansion requirements.

## Active documents

- [Testing and acceptance criteria](09-testing-and-acceptance.md)
- [Implementation roadmap](10-implementation-roadmap.md)

## Historical references

- [Business requirements](01-business-requirements.md)
- [Functional requirements](02-functional-requirements.md)
- [Non-functional requirements](03-non-functional-requirements.md)
- [Provider requirements](04-provider-requirements.md)
- [Model registry requirements](05-model-registry-requirements.md)
- [Security and privacy requirements](06-security-requirements.md)
- [API, gateway and routing requirements](07-api-and-routing-requirements.md)
- [Database and data requirements](08-database-requirements.md)

Retain applicable security, privacy, data-integrity and fail-closed controls from these references. A valid API key or catalog entry does not prove free eligibility. Do not claim unlimited free inference or use paid fallback.

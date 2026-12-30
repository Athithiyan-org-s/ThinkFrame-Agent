# ADR-010: Python-first functional migration

Status: Accepted by owner. Date: 2026-12-08.

## Context

The owner clarified that the main objective is migrating existing
application behavior to Python without functionality loss. Removing
every TypeScript file and dependency is no longer required. This
supersedes the zero-TypeScript and mandatory Next.js removal portions
of [ADR-009](ADR-009-no-typescript.md); the remaining approved stack
and earlier implementation history are unchanged.

## Decision

Python/FastAPI/Pydantic is the primary backend and owns domain logic,
authorization orchestration, data operations, AI execution, workers and
backend contracts. The 2026-12-15 frontend consolidation designates `apps/web`
(Next.js, React, TypeScript) as the only product web frontend. Use its
session-aware server routes for browser requests. Retain Python-rendered
screens for explicit compatibility pending parity acceptance. Keep existing feature behavior, database authorization,
Gemini-only BYOK policy, and rollback paths. No artificial language
percentage or zero-file requirement remains.

During this migration, implement changes without creating or modifying
test files for validation, running tests, validation builds, lint,
type checks, formatting checks, or manually triggering or inspecting
CI. Preserve existing tests and automatic workflows. This is a change
to migration execution, not a claim that untested changes are verified
or production ready.

## Alternatives

- Big-bang TypeScript removal: rejected because it risks functionality
  loss and rewrites browser-native capabilities unnecessarily.
- Retain all domain logic in TypeScript: rejected because it does not
  meet the Python-first objective.
- Python domain services with retained client adapters: selected.

## Implementation sequence

1. Move remaining server-side domain operations into reusable Python
   services. Preserve existing request/response and authorization contracts.
2. Route retained web clients through explicit private Python endpoints.
   Keep rollback paths selectable before operations; never retry an
   uncertain write through the other implementation.
3. Use Python contracts and tooling wherever they own backend behavior;
   keep generated/client-facing TypeScript when required.
4. Keep the Python runtime usable independently. Document retained
   client responsibilities and distinguish implementation from verification.

No hosted changes, live paid inference, merge or deployment authorized.
Existing security policies, release approvals and verification history
remain intact. A later verification activity is outside this migration
instruction. Do not mark unverified work as verified.

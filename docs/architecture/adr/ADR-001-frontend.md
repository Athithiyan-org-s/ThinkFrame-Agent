# ADR-001: Web Frontend

Status: Accepted. Owner approval: 2026-11-28.Context: responsive authenticated AI workspace with streaming, compare and server operations.Options: Next App Router, React/Vite SPA, alternatives.Decision: Next App Router + React + TypeScript; Route Handlers; portable domain packages.Pros: integrated routing/SSR/streaming; cons: server/client coupling. Security: server-only imports, auth, validation, RLS, no secrets in client. Keep domain portable for migration.

[ADR-008](ADR-008-mandatory-polyglot-stack.md) is binding: Next.js/React/TypeScript/JavaScript for web and browser BFF; Python for core domain logic; Go for ingress. No alternative framework without owner approval.

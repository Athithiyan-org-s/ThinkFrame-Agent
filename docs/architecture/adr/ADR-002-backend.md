# ADR-002: Backend/API Runtime

Status: Accepted; revised by [ADR-008](ADR-008-mandatory-polyglot-stack.md).

Python/FastAPI/Pydantic owns domain logic and AI execution. Next.js retains rendering, browser sessions and transitional streaming routes. Go/gRPC is the mandatory ingress and high-concurrency target. Use public HTTPS and private gRPC without bypassing identity, RLS or policy. Python/Go workers and Redis coordination retain PostgreSQL durable state; Rust owns isolated execution. Migrate routes with opt-in switches, contract parity, no ambiguous-write fallback, tests and rollback. Preserve Supabase Auth, Postgres, RLS and Storage. No substitute core runtime without approval.

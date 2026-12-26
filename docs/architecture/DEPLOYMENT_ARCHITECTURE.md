# Deployment Architecture

Status: Mandatory technology target under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md); hosting approval pending.

Environments: isolated development/staging/production app secrets and Supabase projects. No production data in dev. Promote reviewed migrations.

```mermaid
flowchart TD
 Dev[Developer] --> CI[GitHub Actions]
 CI --> Preview[PR preview]
 CI --> Stage[Staging]
 Stage --> Gate[Release approval]
 Gate --> Prod[Production]
 Web[Next.js web/BFF] --> DB[(Supabase Postgres)]
 Web --> Auth[Supabase Auth]
 Web --> Storage[Private Storage]
 Web --> RT[Realtime]
 Web --> Go[Go ingress / gRPC]
 Go --> Core[Python FastAPI]
 Core --> DB
 Core --> Worker[Python / Go workers]
 Worker --> Redis[Redis coordination]
 Worker --> Rust[Rust sandbox]
 Worker --> DB
 Worker --> Storage
 Web --> Obs[Logs/traces/metrics/errors]
 Worker --> Obs
```

Web host: Vercel candidate for Next previews/streaming; validate region, function duration, stream, bandwidth and price. Keep container path; avoid vendor-specific domain code. Use Docker images for Python, Go, Rust and isolated GPU workloads; Terraform/HCL and Bash/YAML manage reviewed infrastructure. Redis is coordination only. Hosting selection requires owner approval. Supabase managed and environment-separated. Observability OpenTelemetry-compatible, Sentry candidate, redacted structured logs.

CI in Phase 02: frozen pnpm install, format, lint, typecheck, tests, build, migration validation, pgTAP/RLS, provider contracts, secret/dependency/code scan, E2E and artifacts. Add Go, Rust, native Apple/Android, C++/CUDA, Redis recovery and Terraform checks as their phases land. Preserve existing runner-smoke workflow. PR preview; staging; production approval and rollback.

Secrets: platform secret store, separate per environment. Publishable Supabase key only with RLS/minimal grants. Provider, encryption, OAuth and privileged DB secrets server-only. Rotate key versions.

Migrations committed, validated on local/disposable Supabase, same artifacts promoted, forward-compatible. Destructive change requires approval, backup and rollback. Synthetic seed data.

Resilience: backup/restore test, worker dedup/retry, health checks, circuit breakers, cost alerts and incident/key-revocation procedure.

## ADR-010 Python-primary implementation boundary

The diagram above records the broader approved stack. In the Python-primary application path the retained Next.js client handles rendering, browser Supabase Auth integration, and bounded caller-token transport. Profile, avatar, workspace, invitations, catalog, knowledge, workflows and AI execution operations are Python-owned; legacy TypeScript implementations are explicitly selected compatibility paths, never retry destinations. The standalone Python web uses the same private core operations, with local-only preview exceptions documented in the core guide. Docker Compose, local Terraform and native launcher definitions align caller-authorized read and explicitly enabled write switches. None of these source changes authorize hosted deployment or activation.

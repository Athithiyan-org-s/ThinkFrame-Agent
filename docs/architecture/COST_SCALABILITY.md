# Cost and Scalability Planning

**Status:** Historical indicative estimates, not a procurement plan. The mandatory stack in [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md) supersedes earlier worker-service alternatives. **Pricing snapshot:** 2026-11-28. All figures are indicative USD; recheck official prices before procurement. AI inference excluded.

## Cost categories

- Web hosting: compute/functions, bandwidth, build minutes, preview environments and domains.
- Database: plan, compute size, disk, backups, connection pooling and HA.
- Storage: uploaded assets, egress, transformations and retention.
- Durable workers: task invocations, execution compute, concurrency, logs/retention and schedules.
- AI providers: tokens, image/audio/video units, embeddings, retries, cached input and provider-specific billing.
- Observability: event volume, traces, logs, error reporting and retention.
- Integrations: search, email, OAuth/API services, webhooks and external tool costs.
- Platform operations: CI minutes, signing/build infrastructure and backup/restore tests.

## Planning bands

| Stage               | Platform baseline estimate | Assumptions                                                                   |
| ------------------- | -------------------------: | ----------------------------------------------------------------------------- |
| Local/dev           |                  $0–$30/mo | Free tiers, local resources, modest CI                                        |
| MVP pilot           |                $25–$100/mo | Supabase Pro starting tier, small web plan, low worker use                    |
| Small user base     |                $75–$400/mo | Production DB, egress/storage, web/worker usage and basic monitoring          |
| Growing             |            $250–$2,000+/mo | Larger DB/worker capacity, higher transfer/storage, observability and support |
| Business/enterprise |                     Custom | HA/dedicated compute, compliance, private networking, retention and support   |

These are budget envelopes, not provider quotes. They exclude model spend, which can exceed platform cost.

## Current official pricing references

- Supabase: https://supabase.com/pricing (Pro currently starts at $25/month; compute, storage, egress and additional projects affect totals).
- Trigger.dev: https://trigger.dev/pricing (Free credits and paid tiers; compute time and run invocations are usage dimensions).
- Temporal Cloud: https://temporal.io/pricing (action and storage usage; operational model differs from Trigger.dev).
- Vercel: https://vercel.com/pricing (plan and metered usage; check current functions/transfer rates).

## Cost-control design

1. Workspace and user hard/soft budgets, plus provider-level caps.
2. Atomic pre-call reservations and settlement/refund after usage.
3. Max input/output tokens and context budget.
4. Model allowlists and cost-aware routing only with explicit user policy.
5. Per-user/workspace/provider concurrency and rate limits.
6. Bounded agent steps, tool calls, recursion, time and retries.
7. Circuit breakers and quota-aware backoff; never retry billing/auth failures blindly.
8. Compare fan-out limited to 2–4 models by default.
9. Usage ledger stores reported vs estimated vs unknown cost, pricing source/effective date and currency.
10. Alerts at configurable spend thresholds; emergency kill switch for agent/provider usage.

## Scale path

- MVP: modular monolith; one Supabase project per environment; managed web; one Python durable job authority in PostgreSQL.
- Early growth: optimize indexes/query plans, pool connections, move heavy reads/aggregations, tune worker concurrency and egress, batch ingestion.
- Growth: scale DB compute, worker queues by workload class, separate media/parser workloads, cache non-sensitive catalog metadata, add read replicas only after measured need.
- Large/enterprise: regional architecture and data residency, HA, dedicated workers, private networking, mandatory Go ingress, Rust sandbox and Redis coordination as staged in the roadmap. Verify resource costs before activation. Budget separately for GPU/training and native build/signing; re-estimate Docker/Terraform infrastructure before procurement.

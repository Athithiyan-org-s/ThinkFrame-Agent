# ThinkFrame AI — Core autonomous intelligence architecture

Status: Binding target with a partial local and hosted implementation in [draft PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90).
Date: 2026-12-13.
Decision: [ADR-009](adr/ADR-009-autonomous-adaptive-intelligence.md).
Implementation: [follow-up register](../AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md).

## Implemented local execution

Saved local chat, local Agent Studio and the local studios use the shared Python graph driver. For ordinary prompts the engine dispatches one execution agent. A multipart objective or a long constrained team request may use one bounded local planning call. The proposal schema accepts zero to two specialist assignments. Each assignment has a supported text capability, scoped objective and explicit dependency. The graph schedules ready assignments together when resources permit and synthesizes the result from available evidence. One unused specialist slot can be reassigned when the initial output exceeds the evidence bounds. For adaptive Chat streams only the answer emits live tokens. The terminal projection includes the validated steps.

Durable runs use the existing PostgreSQL job lease. The local worker persists the plan, revision, dispatch markers, results and incomplete assignments through a fenced RPC. A recovered worker keeps completed evidence and treats interrupted specialist work as unavailable. An interrupted synthesis fails explicitly. Redis remains a wakeup optimization. The caller can reconnect to the existing authenticated run projection for redacted task states, terminal specialist activity and any incomplete assignments.

A specialist may request a dependent text assignment using an unused slot. The controller validates the role, supplies the child identity, fixes its dependency on the parent and persists the revision before scheduling. No tool names or credentials come from a proposal. The first selected instance of a permitted role may receive a caller-selected measurement or digest of the original prompt. No other agent receives the raw tool record. Its recipient can cite findings in later evidence.

The optional specialist worker claims one PostgreSQL task at a time. Each assignment is bound to a root fence, active checkpoint revision, random claim and deadline. Claim and completion reauthorize the parent. A new coordinator may collect a committed response. An ambiguous attempt cannot be retried as a fresh effect. Saved knowledge-backed requests persist revision, ordinal and content digest. Worker context reads check workspace, visibility and expiry before resolving each reference. A saved answer can retain excerpts after a source expires.

## Hosted objective execution

The Gemini chat endpoint accepts objective_start, objective_read and objective_advance. The first request holds a canonical objective and identifies either a direct answer or a planning request. The same bounded Python proposal model validates both local and Gemini graphs. An invalid proposal offers a direct response. New planned roots carry the bounded-v1 delegation marker. If a sole specialist requests help, a released response can create one dependent assignment using the same expansion logic as the local engine. The controller reconstructs older roots without adding delegation to their prompts. Each dependent prompt includes only the objective, its own assignment and bounded prerequisite excerpts. Deterministic IDs bind one request to each node. The browser displays the next request and submits consent with its digest. The database locks the released dependencies, checks the account, credential and model and reuses existing enqueue, quota and receipt boundaries.

Only one hosted job can be active per workspace and actor. Each specialist waits for independent zero-cost release. Activity snapshots can be streamed while the answer is held. A saved objective requires the retained root and every earlier job to resume. Failed or ambiguous effects block progression. There is no silent retry or alternate paid route. Historical staged runs remain available. SwiftUI, Jetpack Compose and the compatibility web client use the same objective commands. A caller with both local and Gemini authorization can explicitly copy bounded excerpts of one to three released answers into a saved local team run. Python re-reads every source under the caller and enforces independent release. This path never transfers local material to Gemini. Local retention applies to the new copy. The run index supports versioned user labels, search, pinning and archival within the original retention period. See the [integration record](../migration/INTEGRATION_IMPLEMENTATION.md) for deployment dependencies.

## 1. Product vision and scope

ThinkFrame is an Autonomous Adaptive Multi-Agent Intelligence Platform.
The user supplies an objective, constraints and any necessary authorizations;
ThinkFrame decides how to achieve it. A simple objective needs one execution
agent. Complex work may need a team or multiple teams. The number and roles of
agents emerge from the task, capabilities, dependencies, risk, results and
remaining resources, not a predetermined agent-count mapping.

Autonomy means planning, selecting and coordinating agents, observing results,
revising plans, resolving recoverable problems and terminating appropriately.
Automation (timers, deterministic dispatch and policy checks) supports autonomy
but does not substitute for context-dependent decisions.

The intelligence engine is the default execution architecture for eligible
chat, agent and objective-driven productivity work. Explicit user-authored
workflows retain their declared semantics; the engine may delegate only
authorized objective-oriented steps. The same client experience works across
web, desktop, Apple and Android. Provider choice remains governed by ADR-008.

Non-goals: unrestricted agents, bypassing approvals, guaranteed success,
continuous unrequested background work, unlimited retries, new hosted
providers or unapproved paid inference. Training and local inference remain
separate Phase 17 workloads.

## 2. Logical architecture

```mermaid
flowchart TD
    U[User objective] --> I[Authenticated objective intake]
    I --> O[Python Autonomous Intelligence Engine]
    O --> R[Assess intent, requirements, risk and resources]
    R --> D{Delegation useful and permitted?}
    D -->|No| S[Single execution agent]
    D -->|Yes| P[Propose plan and select specialist roles]
    P --> V[Validate plan and reserve budget]
    V --> W[LangGraph and durable worker scheduler]
    W --> A[Authorized agent instances]
    S --> E[Governed model and tool execution]
    A --> E
    E --> Q[Observe outcomes and verify evidence]
    Q --> J{Objective satisfied or terminal limit?}
    J -->|Continue within budget| O
    J -->|Terminal| F[Persist and synthesize result]
    F --> U
    O --> L[(PostgreSQL run ledger)]
    W --> L
    W --> C[Redis dispatch hints]
    E --> G[Gemini BYOK gateway]
    E --> T[Rust isolated tools and approval policy]
    O --> M[Scoped pgvector knowledge]
```

The Go ingress and client BFF carry authenticated requests and events; neither
owns agent selection or policy. Python is the only core decision and execution
policy authority. LangGraph coordinates validated plans; it cannot grant
permissions. PostgreSQL is authoritative and Redis is only a dispatch/cache
optimization. Existing Supabase Auth, RLS, Storage and Realtime remain in place.

## 3. Building blocks

| Component             | Responsibility                                                  | Required technology                |
| --------------------- | --------------------------------------------------------------- | ---------------------------------- |
| Objective intake      | Authenticate, validate scope, persist objective and constraints | Python/FastAPI/Pydantic            |
| Master orchestrator   | Assess, plan, select, delegate, monitor, revise, finish         | Python custom engine and agent SDK |
| Capability registry   | Versioned role templates, tool scopes, model capabilities       | Python/PostgreSQL                  |
| Plan validator        | Schema, bounded graph, capabilities, budget, policy             | Python/Pydantic                    |
| Multi-agent scheduler | Fan-out/fan-in, dependencies and bounded revisions              | Python/LangGraph                   |
| Execution workers     | Leases, fenced commits, cancellation, restart recovery          | Python/Go, Redis, PostgreSQL       |
| Model gateway         | Caller-owned credential, eligibility, atomic quota reservation  | Python/Gemini BYOK                 |
| Memory and evidence   | Scoped retrieval, source references, durable artifacts          | Supabase/pgvector/Storage          |
| Tool boundary         | Authorization, approvals, isolated execution                    | Python policy/Rust sandbox         |
| Quality and synthesis | Acceptance criteria, evidence checks, unified response          | Python, governed model gateway     |
| Activity delivery     | Redacted execution events, reconnect, cancel, approvals         | HTTPS/SSE or Realtime              |

Orchestrator, planner, verifier and synthesizer are responsibilities, not
mandatory additional inference agents for every request. A logical agent is
a versioned role with a task, private working context and restricted tool scope;
it is not a distinct trained model. Instances are created per run and released
when their work is complete.

## 4. Execution contract and lifecycle

Persist a caller-scoped root objective with workspace, actor, immutable
objective, constraint snapshot, allowed capabilities, deadline and resource
limits. Persist versioned plan proposals, validated task graphs, scoped agent
instances, dependency edges, attempts, reservations, approval records,
evidence/artifact references and terminal outcomes. Reuse existing durable
ledger contracts where possible; do not introduce a competing job authority.
Exact schemas and migrations require a separate reviewed implementation.

Conceptual objective lifecycle:
accepted -> planning -> queued -> running -> evaluating -> succeeded,
partially_completed, blocked, failed, cancelled or expired. A running objective
may enter waiting_for_approval or return to planning for a bounded revision.
These are proposed domain states; map them to existing contracts before
changing any public API or database status enum.

Planning decisions may use a governed model proposal or the single-agent
execution context. A deterministic validator rejects malformed graphs, cycles,
unknown roles, forbidden actions, excessive delegation, scope changes and
unaffordable plans. Each revision has a monotonic version; preserve completed
evidence and never silently replay completed external actions.

Agents receive only their assigned objective, dependency outputs and authorized
context. Treat other agents' output as untrusted evidence, not instructions
that override policy. Share references to durable artifacts rather than
unbounded transcripts. Coding agents use isolated workspaces and explicit
integration ownership to avoid concurrent conflicting writes.

## 5. Adaptation and scheduling

- Single: one execution agent handles a straightforward task end to end.
- Parallel: independent tasks can be leased concurrently within available quota.
- Sequential: dependency completion gates subsequent work.
- Hierarchical: a delegated lead may propose child work within inherited limits;
  children cannot expand scope or reset the parent's budget/deadline.
- Iterative: a verification finding may justify a bounded revision or targeted
  specialist. Hosted Gemini graphs currently allow at most three child requests,
  including one nested dependent specialist. Each child is advanced with
  explicit caller consent; the existing one-in-flight actor/workspace admission
  remains unchanged.
- Iterative: a verification finding may justify a bounded revision or targeted
  specialist. Do not blindly repeat an unsuccessful plan.

Do not spawn more agents solely because a task is labeled complex. Estimate
benefit, cost, latency, uncertainty and resource availability. If safe,
authorized work cannot proceed, return the best supported partial result and
the missing prerequisite. Do not report fake progress, fake tool actions or
unverified success.

The fast path must not introduce mandatory review/planner model calls for
every simple request. Local deterministic checks may still run. If a simple
request becomes complex, the engine may expand the team after policy and
budget checks. Additional agents are optional execution resources, not proof
of higher intelligence.

## 6. Authority, privacy and resource limits

Enforce limits at the trusted API, scheduler, model gateway, tool broker and
durable write boundary, never in prompts alone:

- Authenticated actor and workspace binding, RLS and per-dispatch reauthorization.
- Server-issued, least-privilege capabilities and approvals for sensitive actions.
- Per-root limits for agent count, concurrency, depth, total tasks, revisions,
  attempts, wall-clock time, input/output size, model requests and token/usage
  budgets. Descendants share the parent budget; atomic reservations prevent
  concurrent overspend. Numeric defaults require policy review and evaluation.
- Gemini-only user-owned keys, independently verified free eligibility, no paid
  fallback; deny execution or stop gracefully when quota is unavailable.
- No credentials, raw private prompts or unrestricted context in queue
  payloads, logs or third-party traces.
- Rust isolation, resource limits and explicit egress/filesystem/tool policy.
  Agent output cannot authorize shell, browser or external side effects.
- Cancellation and permission revocation propagate to all child tasks, with
  late results rejected by the current durable lease/fencing token.
- Idempotency keys, transactional outbox, bounded retries and reconciliation
  before retrying uncertain external effects. Resume from committed evidence.

## 7. User experience and observability

Provide one conversation or objective surface and one coherent final response,
with optional agent activity: actual assigned roles, accepted tasks, queued/
running/completed/blocked states, dependencies, evidence and artifact links,
budget/usage, approvals and cancellation. Progress is derived from durable
events; display indeterminate progress when no reliable denominator exists.
A reconnect fetches the canonical run state, then resumes event delivery.
Never expose private internal reasoning or credentials as agent activity.

Use correlation IDs for root runs, revisions, tasks, attempts and model/tool
actions. Track completion quality, latency, model calls, tokens, concurrency,
replans, failures, cancellations and policy denials using redacted metrics.
Compare adaptive execution with the single-agent baseline for task families.
Prefer the simpler approach when collaboration offers no measured benefit.

## 8. Deployment and staged rollout

Use existing Python core services and the shared gateway. The initial
integration must work with deterministic offline fixtures and disposable
database resources. Integrate eligible Gemini execution only under existing
authorization and free-tier gates; do not enable live inference by adding
this design. Later stages add tools, memory, LangGraph collaboration,
Redis/Go worker coordination, client activity and production hardening.

Maintain compatibility with the TypeScript BFF, existing API contracts,
and legacy behavior until parity, rollback and applicable release evidence
are established. Proposed feature flags must default to off until approved.
Reuse Codex Cloud for Linux development and GitHub Actions for platform
builds; GPU and native toolchains remain separate assigned-phase environments.

Follow the [implementation register](../AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md)
for ordered work, dependencies and acceptance criteria. This document
specifies target behavior, not a deployed capability.

## Resource and consent boundaries after 967fa29

Agent presets store a role subset, a supporting output budget of 0–768 tokens and a maximum concurrency of one or two. The answer keeps its own limit. The controller reserves planning before generation and divides remaining capacity across permitted slots before a wave begins. A lost planner leaves a direct answer path. An interrupted synthesis is never replayed. Tool grants are transient and do not follow saved templates. Journal entries report caller activity and never confer authority.

Gemini bounded-v2 roots may offer one reassignment after a released incomplete answer. The original bounded-v1 and unmarked prompts retain their original reconstruction rules. Stopping a root serializes with admission of new children. A missing recorded child blocks reconstruction. Independently granted comparisons reuse the exact original prompt, keep the same credential and require a new request and explicit confirmation. Model scope is limited to the primary or a separately provisioned connection grant, independently approved by the worker. Held text stays private until receipt reconciliation.

A scheduled objective is a terminal consumer of one successful workflow result. It inherits the schedule owner and cannot introduce a tool, a hosted model or a new source. The local coordinator polls completed event receipts. Row locks protect both the authorization and follow-up enqueue. The workflow and local objective have separate execution state and cancellation. Redis can accelerate discovery only.

### Recovery and external effects in the integration branch

The optional hybrid recovery consumer accepts only an opted-in root with a confirmed pre-dispatch evidence failure. An unknown, held, settled, cancelled or reserved request cannot cross this boundary. The recovery has a separate local admission and can be followed through the original objective. The agent SDK adapter runs a bound model invocation under existing policy. Workflow dependency waves use deterministic readiness and retain the same authorization and lease checks.

Only a human can promote saved studio output to external delivery. The author requests review, another active administrator reviews the payload and the author releases it. PostgreSQL authorizes the saved bytes, recipient and claim. A dedicated process handles the signed HTTPS request. Redis and model output have no authority to grant or repeat an effect. See the [integration record](../migration/INTEGRATION_IMPLEMENTATION.md#operations-and-rollback).

### Adaptive intake and lease handover

New hosted roots use bounded-v3 with explicit intake identity even for direct answers. Earlier formats use their own deterministic reconstruction. Intake signals distinguish questions and transformations from reference text. Model proposals remain subject to the same finite graph validator. An incomplete local result can use a remaining authorized slot to narrow the question. A replacement coordinator may claim an assignment for a newer fence only if no consumer ever claimed it and the original request, checkpoint revision and deadline are still valid. A completed reply can be collected without repeating inference.

A schedule can take an eligible local answer into a separately admitted pure tool job. PostgreSQL stores a reference and the fixed tool choice. The workflow worker reauthorizes the source before and after sandbox execution. Model text cannot select the operation. The compute registry filters profiles by workspace and binds each inference to a configured engine, device, digest and maximum output. Its inventory does not grant access to other workspaces or hosts.

### Context-aware hosted intake and execution lifetime

The context preview for an adaptive objective binds the caller, workspace, exact outgoing prompt, model, output limit and request UUID. Recompute it on confirmation using private sources only. The saved copy remains in the retained request independently of the original. The context-v1 manifest evaluates the message for planning and treats excerpts as evidence only. Every additional request has its own preview and consent. New bounded-v4 and context-v1 roots prefer independently released finish reasons when assessing whether an assignment was cut short. Retain historical replay policies.

Scheduled Rust follow-ups use a separate expiring authorization reference bound to the original job. A job created later with the same UUID cannot reinstate it. The reference is separate from the historical identifier used in the receipt.

### Scheduled branches and scoped reads

A branch is an explicitly authorized dependency edge within a saved schedule. Each objective still uses adaptive intake. A receipt and child admission commit together. A missing predecessor cannot be replaced with a later job using the same ID. Tool steps consume the original retained answer through the worker lease. The metadata research grant is confined to one matching role in one request. A new repository lookup must reproduce the reviewed snapshot before any data enters local model context. Agent-generated arguments cannot change the account, network target or fields.

### Reservation and start semantics

A distributed consumer receives a short-lived opaque claim before the ledger releases the assignment. A second consumer may reserve abandoned work once while no start has succeeded. The start transition rechecks parent lease, checkpoint, membership, input authorization, worker and fence. After start the system will only collect committed evidence or record missing work. It never assumes that a timed-out call did nothing. For dependent local assignments, a predecessor's known completion count can free unused support tokens. Uncertain attempts retain their full charge. Per-call ceilings and the separate final response reserve remain unchanged.

### Joint inputs and private evidence

A scheduled objective can require multiple earlier steps from its own trigger receipt. PostgreSQL records an admission only once, locks retained predecessors, checks authority and expiry, and copies labeled untrusted excerpts only when every source succeeded. Joint inputs share 720 characters across sources and the whole prompt must fit 2,000 bytes. A single input keeps its existing 1,000 character allowance. A Rust tool still receives a single authorized answer by reference. Role admission can restrict fresh durable jobs independently of the original schedule consent.

On local team paths the planner sees the subject. Specialist prompts and synthesis retain separate reference space and represent evidence as untrusted data. Gemini transfers in either direction support exact previews and consent. Ranking observations use at most 24 released streams within one day for the same caller, workspace, model and credential. Three observations are needed for a latency tie breaker. A route preview confers no authority.

### Structural local plans

Eligible explicit lists of independent deliverables or a chain separated by “then” can bind approved roles without planner inference. The local coordinator derives stable IDs and rejects ambiguous, duplicate, oversized or unauthorized matches. Other tasks retain adaptive model planning or the single-agent path. A two-part structural graph can use a third specialist for a leaf delegation or reassessment. All plans keep four model calls including synthesis, at most two parallel calls, the original 768 supporting tokens or lower policy limit, and at most 512 final tokens. A recovered structural plan must match its original request and role policy. Hosted intake continues to use its own versioned consent and slot rules.

### Public citations and transcript authority

A one-use Research Studio DOI grant identifies one role and a caller-entered public identifier. Python binds the configured workspace and fixed Crossref origin, accepts no redirect or custom endpoint and rechecks the caller around the read. Only bibliographic fields enter untrusted agent evidence. Public lookup cannot be combined with private retrieval. The PostgreSQL journal keeps the invocation outcome without the DOI.

Imported conversation files carry no agent authority. Explicitly selected text becomes an untrusted draft excerpt. Execution and accounting still require the current authenticated session and fresh authorization.

### Allocation and adaptive replay

New local checkpoints store grants in assignment order, including any unused child slot. The coordinator apportions the supporting output budget with a minimum per slot bounded by the request ceiling. Longer briefs, explicit requests for detail and dependencies receive relative weight. A concise request receives lower weight. A final structural child can borrow unused measured predecessor tokens once. Missing evidence cannot fund another call. A dependent leaf can propose a child without dropping the leaf's own ancestors when validating the revised graph.

Gemini bounded-v6 and later and context-v3 share serialized space across dependency excerpts. Short excerpts return their unused space to the remaining sources. Historical versions retain the previous serialization so approved digests remain reproducible. The bounded-v7 plain task envelope reserves room for the complete task, assignment, policy and evidence within the existing provider budget. Oversized planner proposals cannot dispatch an unbounded child. The user still reviews every additional request.

The optional ORCID link is personal attribution. It conveys no workspace role, model authorization, tool capability or autonomous publication right. A user-selected DOI remains subject to the same one-use research grant as a manually entered identifier.

### Workflow restart and revocation

A worker can retain pure node results under the current durable PostgreSQL job fence. Restoring progress requires the authorized input snapshot, its digest, the predecessor set and an active lease. Losing the lease or an ambiguous checkpoint reply ends that attempt. Redis carries no intermediate authority. The caller sees only structural activity until final release. Schedule revocation alone blocks future launches. A separately confirmed halt requests cancellation across retained runs, including adaptive children and tools, without undoing committed work.

A durable local team grant is separate from a reusable policy or marketplace definition. The caller selects exactly one allowed recipient and pure operation at submission. PostgreSQL binds the grant to the job and supplies only its original prompt for inspection. The coordinator claims it under the active fence before invoking Rust. Specialist workers receive evidence in an authorized assignment, never a tool socket or transferable capability. If the selected role is absent, no invocation is made. A lost response cannot reopen a spent grant. The caller journal is informational and has no authority over consumption.

### Explicit dependencies and replay

A structured-v1 request binds the serialized objective, task selection and authorized source receipts. When the intent already identifies separate deliverables the first request can perform specialist work. A later join receives released prerequisite evidence within the same budget. No grant carries over to a second Gemini call. Recovery reconstructs the original request version. Preserve legacy readers across rollouts. The local coordinator can persist independent replies before its slowest sibling completes. Worker lease and actor checks still apply. Comparable account-local receipt observations influence model ordering only.

### Private source availability

Knowledge retrieval uses the actor session and optional personal filing filter. The local embedding model can supply the vector query. Only the approved private excerpts appear in Gemini input. The server reconstructs and binds the selection on confirmation. New structured context roots use context-structured-v1. Only the message supplies assignments. PostgreSQL retains compact prefix digests with the queued prompt and checks the referenced private rows at the dispatch barrier. Removing a source after that boundary cannot retract provider input. The existing history retention and forget commands still govern saved copies.

The private retrieval query applies RLS, personal collection membership when selected, ownership, visibility and expiry before ranking. Distinct documents contribute their highest-ranked excerpt first. The shared serialized budget then limits the evidence shown for consent. Artifact delivery uses a different authorization path. A model cannot request, approve or release a transfer on the user's behalf.

### Hosted objective plan persistence

When enabled after migration acceptance, the Python objective reader stores the validated manifest and bounded specialist graph in a private PostgreSQL plan ledger. Every adaptive revision is optimistic and bound to the root job, caller, workspace and manifest digest. This ledger stores plan metadata only; `durable_jobs` remains the sole execution and claim authority. It does not change the serialized hosted admission, per-child consent, quota or receipt rules. The feature flag remains off until the forward migration is applied and accepted.

### Explicit external effects

Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only. See [the fixed receiver contract](EXTERNAL_ACTION_RECEIVERS.md). Agent output provides evidence only; no agent or model has authority to request or approve external effects.

### Compute placement and transfers

The [shared route contract](COMPUTE_ROUTING.md) binds each reviewed objective to an immutable local deployment or a current Gemini connection. Independent roots can exchange one bounded excerpt with explicit review. The dispatcher rechecks the source, credential revision and current authorization. The existing worker lease determines resource occupancy. The neural worker receives typed generation requests and cannot issue hosted calls or grant tools.

### Versioned route roots

Migration 20261214041000 groups individually approved route decisions under a [shared budget](COMPUTE_ROUTING.md). Each downstream transfer depends on a retained result and matching ancestor digests. Changes to the tree require a fresh preview. Route allocations do not authorize hosted child calls.

### Native desktop workspace

Phase 20, AAI-08/09 and S7 now include independent Tauri session management, route consent and activity controls. The remote workspace retains its isolated webview. See [implementation and remaining parity](../migration/INTEGRATION_IMPLEMENTATION.md#desktop-bridge-checkpoint). No platform acceptance recorded.

### Reviewed conversation transfers

Phases 06, 08, 09 and 20, AAI-02/06/08 and S2/S5/S7 include reviewed follow-ups in five clients. The existing queue, consent and receipt gates still apply. [Source and remaining work](../migration/INTEGRATION_IMPLEMENTATION.md#reviewed-conversation-checkpoint). Runtime acceptance pending.

### Loaded context and released evidence

Phases 06, 09, 13, 17 and 20, AAI-03/04/05/06/07/08 and S2/S5/S6/S7 now include context-bound local selection, reviewed inventory changes and local synthesis of retained sibling outputs. [Commit evidence and open work](../migration/INTEGRATION_IMPLEMENTATION.md#model-lifecycle-and-synthesis-checkpoint). No runtime acceptance recorded.

### Private media operations

Phases 12, 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 include scoped offline processing, source receipts and retained visual answer search in five clients. [Source records and open work](../migration/INTEGRATION_IMPLEMENTATION.md#private-processing-checkpoint). No runtime acceptance recorded.

## Registered loaded-context binding · 2026-12-14

Registered local routes now publish advertised, configured, loaded and effective runtime context and slot counts through the existing listener registry. Reviewed route decisions bind the complete profile; the first registered claim records objective, route revision, artifact/device/inventory identity, worker/fence and generation ceiling in the existing local run. Replacement fences must retain that profile; specialists independently check their runtime. All five route clients display context state and conservative input/output allowance, distinct from exact template token counts at dispatch. Migration 20261214055000 is source-only. The existing 4096 platform ceiling remains; missing observations block execution.

Source commits `70f394e65e859d59349e7ad1b50cdfd28a8c04db` and `419816f078cddd2efcd8638647b165eef3cbadac`. AAI-03, AAI-04, AAI-05, AAI-07, AAI-08, AAI-09; S2, S5, S6, S7. No validation, CI inspection, hosted migration, activation or deployment. Historical registered jobs without a complete profile cannot be silently rebound; drain or obtain a fresh reviewed route. The original live head did not contain migration 54000 or the documented composite-media implementation; those missing components are unfinished. Next restore the missing media source and continue mixed local/Gemini graph placement.

## Exact graph grants and immutable revisions · 2026-12-15

The source controller now evaluates independently typed media, local and Gemini authorizations alongside fixed-input tool/knowledge grants. Exact final payloads and current released receipts remain required; dependent evidence cannot broaden a grant. Local prompts use one coordinator reservation with independent worker/tokenizer remeasurement. Gemini requires separate affirmative inference and context-transfer consent, ordinary strict-free and quota admission, and independent settlement. No new queue or scheduler is introduced.

Adaptive observations and proposals reuse the existing internal controller and route-root histories. Accepted revisions preserve old definitions/attempts/receipts, require fresh observation and explicit owner acceptance at a quiescent boundary, revoke remaining old grants and assign new identities to replacement operations. A proposal or accepted plan is not execution permission. Partial synthesis remains partial when the revision omits original work. The retained native and web revision interfaces now reuse that exact contract. Broader recovery remains separately tracked.

See [the exact source contract](../migration/GRAPH_AUTHORIZATION_AND_RESOURCES.md) for current bounds, retention, accounting evidence and remaining work. These implemented constraints do not declare full phase or production completion.

## Exact context-aware local planning and evidence packing · 2026-12-15

The local objective engine now selects prospective planner slots from the existing output budget and role policy, measures the complete planner prompt with the loaded tokenizer before any inference reservation, and uses a direct answer only when that prospective planner is known not to fit. Other measurement/route/authorization failures fail closed. Existing positional checkpoint reservations preserve the historical slot allocation on resume; older snapshots without these grants retain their legacy rule. Specialist and synthesis preparation preserves the previous packing when eligible, can use the full bounded transport envelope for a longer required objective, and performs at most four exact non-generative measurements while reducing only optional reference/evidence excerpts after a context overflow. Required objectives, system instructions, tool evidence and existing model identity are not shortened or changed. A pre-dispatch specialist context limit leaves that task incomplete while independent branches can continue. The final measured payload is bound to the single existing inference reservation and independently rechecked on dispatch; outer exact-authorized graph model calls retain their original single-call prompt unchanged. No provider transfer, second scheduler, ledger or migration is introduced. Source: `apps/core-api/local_agent.py`. Applies to AAI-02/03/05/07, Phases08/10/13/17 and S5/S6. This does not remove existing API byte limits or enable arbitrary long-context execution. Runtime acceptance remains pending; no prohibited validation, CI activity, activation or deployment was performed.

The semantic in-flight fencing/shutdown unit is confirmed on PR90 at `d28c2624db6706ead719a733220b7945222c6179`. All earlier migrations, including knowledge024 and semantic025, and their source contracts are preserved. Streamed PCM026, graph outcome/recovery027 and broader source requirements remain distinct continuations; no whole phase or sprint is marked complete.

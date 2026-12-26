# ADR-009: Autonomous adaptive intelligence as the core execution architecture

Status: Owner-directed architecture integrated in [draft PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90). Runtime coverage is tracked separately.
Date: 2026-12-13.

## Context

ThinkFrame must accomplish user objectives, not merely run predetermined chat
or agent workflows. The owner specified that a simple request should use one
execution agent, while complex objectives may require multiple collaborating
specialists. The system must act **autonomously**, not merely automatically:
it determines and revises its own plan within authorized boundaries.

[ADR-008](ADR-008-mandatory-polyglot-stack.md) remains the binding technology
decision. [ADR-004](ADR-004-agent-orchestration.md) remains the bounded runtime
foundation. This decision refines their execution model, not their security,
provider, infrastructure or phase requirements.

## Decision

Make the Python Autonomous Intelligence Engine the shared execution entry point
for conversational objectives, agent runs and subsequently eligible workflows
and productivity capabilities. It selects the smallest effective team,
constructs a validated task graph, schedules authorized work, observes results,
replans when justified and synthesizes the final result.

- Simple objectives use one execution agent, without mandatory specialist fan-out
  or an additional planner model call when the existing agent can answer safely.
- Complex objectives use a dynamic set of agent instances, specialized by
  capability, instructions, scoped context and permissions. Agent count is not
  determined by a fixed complexity-to-count table.
- Independent tasks may run concurrently; dependent tasks wait for prerequisites.
  Hierarchical delegation and iterative review are bounded by the parent run.
- Agent selection, planning and revisions are reasoned proposals; trusted
  server-side policy validates them before execution.
- Objective completion, partial completion, blocking, cancellation and failure
  are explicit terminal outcomes. Agents cannot declare success without evidence.

Multiple agents may share the same eligible Gemini model. No additional hosted
provider, paid fallback, autonomous credential selection, arbitrary tool access,
model-controlled permission escalation or self-modifying production code is
authorized. Keep human approval for sensitive actions and strict-free BYOK
requirements.

## Alternatives considered

- One agent for every objective: simpler and less costly, but limits delegation
  and parallel execution for complex objectives.
- Fixed multi-agent pipeline: predictable, but wastes resources on simple work
  and cannot adapt team composition to unexpected dependencies or failures.
- Unrestricted autonomous swarm: flexible, but unbounded cost, duplicated work,
  unsafe side effects and weak accountability are unacceptable.
- Chosen: bounded adaptive autonomy with a single-agent fast path, dynamic
  specialist delegation, durable state and server-enforced policy.

## Consequences

The adaptive engine becomes a core product requirement rather than an optional
Agent Studio mode. Planning, scheduling, reconciliation and synthesis must share
one authoritative run ledger and existing identity, quota and tool boundaries.
Additional model calls and concurrent execution increase rate-limit pressure and
can reduce quality; evaluate against a single-agent baseline. No production
release or live credential use is approved by this ADR.

## Follow-ups

- [Core intelligence technical design](../AUTONOMOUS_INTELLIGENCE.md)
- [Implementation follow-up register](../../AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md)
- [Roadmap](../../ROADMAP.md)

This ADR records the requested direction and design; it does not claim runtime
implementation, phase completion or production verification.

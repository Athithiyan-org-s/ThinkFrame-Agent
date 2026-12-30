# Checkpoint 03: offline provider gateway

## Accepted baseline

Checkpoint 02 is integrated by non-forced fast-forward into
`develop-python-first-polyglot` at
`0be496fe6122b858021f48f8299583f5e351db94`. The verified tree is
`e5285bf4205464eb31dcae49692810179f0844d6`. Develop
`7f1df3542115651fdc27170b9d5e96b0743b71ca` is an ancestor. PR #52 is
integrated; PR #49 remains the central draft and has not merged into
Develop.

- [Python CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47611092879): 148 tests, Ruff, dependency audit, OpenAPI and Docker.
- [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47611092859): 219 TypeScript unit, 16 dedicated HTTP acceptance, 22 browser and one Python bridge browser test.
- [Database CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47611092943): migration replay, tenant isolation, 99 pgTAP assertions.
- [Hosted runners](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47611092894): X64 and ARM64.

## Candidate implementation

`provider_contracts.py` defines strict identity, capability, credential
reference, request and response contracts, normalized stream events,
usage and execution-policy interfaces. `provider_gateway.py` resolves
existing discovery adapters for OpenRouter, Gemini and Groq. The private
routes use the common registry without changing URLs, wire contracts,
credential selection, switches or operator authorization.

`provider_stream.py` accepts only supplied byte streams. It supports
OpenAI-compatible/OpenRouter/Groq SSE and native Gemini SSE. Maximums:
4 MiB response, 128 KiB frame, 10,000 events and 30-second overall deadline.
Incremental UTF-8, LF/CRLF/CR, keepalive, cancellation and cleanup are
tested. Compatible streams require both a valid finish reason and DONE;
Gemini requires a supported finish reason and clean EOF. Unknown token
usage or cost stays unknown. Reported nonzero or malformed cost is
rejected; exact decimal parsing prevents numeric underflow from becoming
zero. These are defensive response checks, not a guarantee against a
charge. Tools, multimodal output and unsupported finish reasons fail
closed. There is no automatic retry or network inference transport.

OfflineGateway accepts only an explicitly injected synthetic adapter,
rejects all credential references and real providers and defaults to
execution denial. The fake provider is confined to the test suite and
excluded from the container. No inference route is added. Existing
TypeScript discovery/streaming implementations and rollback remain.

Provider protocol references (reviewed 2026-12-06):
[OpenRouter streaming](https://openrouter.ai/docs/api/reference/streaming),
[Groq API reference](https://console.groq.com/docs/api-reference),
[Gemini GenerateContent](https://ai.google.dev/api/generate-content).

## Verification and remaining gates

151 focused local Python tests passed on Python 3.13.5: 78 recovered
discovery and 73 new gateway/stream tests. Local compilation passed.
The local environment lacks the complete pinned dependency closure,
pnpm, Ruff, Docker and Supabase CLI. Exact-head hosted checks are required
before integration. Tests use synthetic data and mocked upstream streams.
The public web route is unchanged, and existing TypeScript tests remain
the independent compatibility reference; no full Python-to-TypeScript
inference bridge is claimed.

No live provider calls, credentials, schema migration or hosted data
changes. Checkpoint 04 must reuse the existing service-only PostgreSQL
registry and atomic quota RPC; a quota reservation alone is not execution
permission. Verified account and credential binding, settlement and
ambiguous-execution recovery remain required. Phase 04 hosted Auth/email
and Phase 05 release acceptance are still open. Do not integrate PR #49
into Develop or deploy without separate approval.

## Accepted integration

PR #54 was fast-forwarded into the migration branch at
`4a3b286fb3c9a530029d3a473971391720e36390` with all exact-head checks
passing, including 221 Python tests. The synthetic-only execution
boundary remains unchanged.

- [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334333)
- [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334385)
- [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334323)
- [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47612334365)

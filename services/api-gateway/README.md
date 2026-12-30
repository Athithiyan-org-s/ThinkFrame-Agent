# ThinkFrame Go API gateway

This is a local-only transitional read gateway for Sprint 3. It does not change
the active Next.js ingress and cannot perform writes, provider execution,
credential management, or arbitrary proxying. The private FastAPI service
remains the authentication and domain authorization authority.

## Local development

Start the existing private Python core on a loopback address. From this directory:

```powershell
$env:THINKFRAME_GATEWAY_UPSTREAM = 'http://127.0.0.1:8000'
$env:THINKFRAME_GATEWAY_LISTEN = '127.0.0.1:8080'
go run .
```

- GET `/health`: gateway liveness.
- GET `/ready`: bounded upstream readiness probe.
- GET `/v1/profile`, `/v1/workspaces`, `/v1/workspaces/{uuid}` and
  `/v1/workspaces/{uuid}/members`: caller-bearer authenticated reads delegated
  to the Python core. No cookie or caller-controlled identity headers are
  forwarded.

All other paths, methods and query parameters are rejected. The upstream is
fixed to a loopback HTTP origin, redirects are not followed, concurrency is
bounded at 16, requests have a 10-second deadline, and JSON responses are
bounded to 2 MiB. The gateway emits no request bodies or tokens in logs.

## Verification and limits

Local Go 1.23.2: `go vet ./...`, `go test -race ./...` (five test functions)
and `go build .` passed against disposable loopback fixtures. Hosted CI
repeats these checks. No real database, credentials, or provider calls were used.

This is not complete Sprint 3 acceptance. The required gRPC service contract
and transport, supported audited production Go toolchain, service identity/TLS,
per-caller rate limits, streaming, real Python/Supabase parity, load testing,
metrics and approved ingress activation remain open. The local environment
could not resolve the Go module proxy to fetch gRPC dependencies. Do not expose
this service publicly or route production traffic through it.

## Expanded local read routing (implementation candidate)

Additional read routes: dashboard summary, workspace activity and usage, organization activity, Gemini connection status and Model Hub preferences. Query keys are route-specific, single-valued and bounded. Python remains authorization authority. See the [local Compose instructions](../../docs/migration/PARTIAL_STACK_IMPLEMENTATION.md). These additions are unverified; earlier verification refers to the previous gateway.

## Private bounded JSON and SSE forwarding

The gateway uses explicit anchored route patterns. Optional writes (THINKFRAME_GATEWAY_WRITES_ENABLED=true) forward selected bounded JSON domain operations; privileged credential and internal endpoints remain excluded. Optional SSE (THINKFRAME_GATEWAY_STREAMS_ENABLED=true) forwards the Python offline events endpoint with a 35-second/8-MiB bound. Per-bearer in-flight cap is four; global capacity stays bounded. No mutation replay or public ingress. Earlier malformed route declarations were replaced. Implementation only; no tests or CI checks run.

## Optional private gRPC transport

See [polyglot implementation ledger](../../docs/migration/POLYGLOT_COMPLETION_IMPLEMENTATION.md). HTTP remains the default. The alternate Dockerfile generates protobuf stubs and enables mTLS transport with a fixed service identity. Both HTTP/SSE responses and caller authorization remain owned by Python.

## Device HTTPS and remaining route parity (implementation candidate)

Default listener remains loopback. The optional device HTTPS overlay accepts only a literal private IP and high port, an exact certificate Host name, and an operator-supplied TLS identity. Core and gRPC remain loopback. No wildcard binding, forwarded identity, internal metrics access or public ingress. Remote requests have bounded IP admission (burst 20, refill five per second, at most 1024 peers) alongside existing concurrency limits. Shared NAT peers share this limit. Gateway-generated random correlation IDs propagate to Python over HTTP or gRPC; logs contain ID/status/duration only. Explicit local context chat has a 125-second deadline. Credential PUT/DELETE require write permission plus a separate Gemini connection flag at gateway and bridge; Python retains all authorization and ownership checks. Devices require a trusted certificate and exact configured HTTPS host/port. No deployment or verification performed.

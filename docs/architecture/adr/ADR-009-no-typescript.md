# Historical decision: Eliminate repository-owned TypeScript

[ADR-009 for autonomous intelligence](ADR-009-autonomous-adaptive-intelligence.md) is the active architecture decision with this number.

Status: Superseded in part by [ADR-010](ADR-010-python-first-functional-migration.md), 2026-12-08. Historical implementation record.

The zero-TypeScript and mandatory Next.js removal requirements below are historical, not current acceptance gates. The current owner direction is functional Python-first migration with necessary TypeScript retained and testing excluded from migration work. Preserve the implementation checkpoints below.

## Context and decision

The owner has expanded the Python-first migration to explicitly remove all
TypeScript, including TSX and declaration files. This supersedes the
TypeScript and Next.js requirements of ADR-008 and ADR-001, not the other
approved polyglot layers. Use Python 3.13 and FastAPI for the public web
server, server-rendered HTML and CSS, with minimal browser-native JavaScript
where streaming and interactive controls require it. Browser-native code is
not a TypeScript backend. Retain Python domain services and all approved
non-TypeScript languages. Future Tauri clients must not require TypeScript;
evaluate a plain JavaScript or Rust-backed bridge before implementation.

Use a staged replacement, not a file rename, generated-code exclusion, or
big-bang deletion. Preserve the existing UI, auth/session security, RLS,
API shapes, durable workers, Gemini-only BYOK policy and original SQL
migrations. No hosted changes, live AI usage, deployment or merge authorized.

## Alternatives considered

- Retain TypeScript in the frontend: rejected by the new owner requirement.
- Rename TypeScript to JavaScript: rejected as a substitute for porting
  application behavior to Python.
- Python server-rendered HTML with small native browser scripts: selected
  to retain browser standards without a TypeScript build chain.

## Migration baseline and implementation sequence

The default Develop snapshot c7127375db1b47d723c8cad25d9390b2d46ccc2b
has 132 tracked TS/TSX files and 7 Python files. The consolidated candidate
(PR #86, head 587c819c88a6cd361963d72b01d7f191f703aa8c) has 186 tracked
TS/TSX files and 84 Python files. Use that candidate as the parent for
this stacked implementation; its outstanding acceptance remains outstanding.

1. Replace the public landing page with the independent Python web process.
2. Port login, signup, verification, password recovery, callbacks, cookie
   sessions, CSRF, invitation flows and signout.
3. Port the authenticated shell, workspace/team administration, profile,
   avatar, account settings, navigation and preferences.
4. Replace Model Hub, Gemini BYOK settings, chat, compare, agent and
   knowledge screens and their transitional Next.js API routes.
5. Replace remaining TypeScript domain code and shared contracts with
   Python implementations, Pydantic models and Python contract generation.
6. Port browser checks and tooling to Python equivalents; replace the
   Next.js build/start flow and update CI, prompts, deployment and roadmap.
7. Remove obsolete TypeScript files only after their replacements provide
   parity; require zero tracked .ts, .tsx, .mts, .cts and declarations.
   Also remove TypeScript-only generated artifacts, configurations and
   direct project TypeScript compiler/build dependencies. Do not use
   Linguist overrides to achieve the target.

## First implementation

The new independent ASGI entrypoint public_web.py renders the branded landing
page with CSS and the original SVG. It exposes only public GET/HEAD routes,
no domain API, no sessions, no credentials and no live inference. The
internal foundation card is absent, matching the owner's separate request.
Next.js remains the default. Its development-only opt-in rewrite selects
the Python page at a fixed loopback origin; auth and app routes still use
the existing implementation. It is not a production cutover.

Local isolated Python checks: three HTTP test functions passed under Python
3.13.5, FastAPI 0.128.2, Starlette 0.50.0, HTTPX 0.28.1 and pytest 9.0.2.
Python compilation passed. The repository-pinned environment, browser
layout, proxy integration and full CI were not verified locally. Git clone
was blocked by DNS. No TypeScript files have been removed in this slice.

## Consequences and follow-up

Python rendering reduces the TypeScript footprint after cutover but requires
explicit session, streaming, accessible interactions and browser state
design. Browser-native JavaScript and HTML/CSS remain necessary where
applicable. Update all active architecture docs, phase prompts and stack
checklist as replacements are implemented. Keep existing checklist
completion counts and historical evidence intact; no sprint is newly
verified by this candidate.

## Second implementation checkpoint (2026-12-08)

The standalone `python_web:app` candidate now adds local-only Auth and
server-side session handling plus caller-bound dashboard, profile and
workspace routes. It uses the existing core instead of duplicating
domain policy. The separate Dockerfile does not package the private API.
See [local preview instructions](../../../apps/core-api/PUBLIC_WEB_PREVIEW.md).
Nine isolated tests and eight live loopback routes passed locally.
New CI adds disposable login/core route acceptance and a container smoke.
No production routing, email confirmation acceptance, full UI parity or
TypeScript deletion is claimed. Remaining files must be migrated, not
hidden or merely renamed.

## Third implementation checkpoint (2026-12-08)

The preceding checkpoint `ecb293d5479cceafec94b5eef3393762801fdac9`
passed all five PR-triggered workflows. The current extension adds
workspace selection, scoped dashboard details, personal/organization
settings, and team role/removal operations through the existing private
core. Workspace membership is checked before access; owner/admin UI
controls do not replace the core and database authorization. Revoked
workspace selections are discarded. Mutations have no automatic retries.

Twelve isolated HTTP tests passed, and the disposable integration check
was extended to verify scoped selection and settings/team reads. Fresh
pinned CI is required for this change. Windows checkout conflicts were
resolved on this migration branch in `928c04d7c07581357c8ee60bdad68cae702d6efc`: identical lowercase
roadmap and master-prompt copies were removed, the canonical uppercase
documents were preserved byte-for-byte, and a tracked-path collision
guard was added. Develop and parent branches were not rewritten.

Still incomplete: hosted authentication and durable sessions,
invitations, avatar/storage, account preferences, complete AI frontends,
streaming, UI parity, tooling migration and removal of all TypeScript.

## Fourth implementation checkpoint (2026-12-08)

The preceding workspace checkpoint `dd82376ea3e0a65ad0d69d721c48eae421689473` passed
all five PR workflows. The Python web now renders functional Chat,
Compare, Agent Studio, Knowledge and Memory, read-only Model Hub,
Gemini connection, workspace activity and usage screens through the
existing private core. Each operation has a fixed method/route, validated
scope, bounded form input and escaped rendering. Synthetic execution is
restricted to disposable GitHub-hosted acceptance exactly as in the core;
normal preview sessions do not gain live execution. Credential changes
use the existing revision-bound Gemini BYOK API, never direct provider
calls or service keys. Run results can be refreshed from durable state.

Nineteen isolated HTTP tests passed locally, including feature lifecycle,
secret redaction and invalid/cross-workspace input rejection. Container
packaging and disposable HTTP checks are extended. Pinned CI is pending.
Production session design, invitation/avatar/account settings, streaming,
complete visual/accessibility and module parity, and actual TypeScript
source/configuration/dependency removal remain unfinished.

## Fifth implementation checkpoint (2026-12-08)

Python account and profile preferences, help, browser theme, caller-owned
avatar lifecycle operations, and optional manual invitation lifecycle
are implemented. The existing RLS and avatar/invitation RPCs remain
responsible for authorization. Unknown avatar publication outcomes retain
both candidates. Invitation URLs are moved into a short-lived HttpOnly
cookie and immediately redirected to a token-free path. Access logging
must remain disabled in the loopback preview. No invitation emails are sent.
25 isolated HTTP tests and compilation passed locally; fresh exact-head CI,
real disposable storage/invitation acceptance, hosted email, production
sessions, full UI and streaming parity, and zero-TypeScript cutover remain
outstanding. No TypeScript files are removed by this checkpoint.

## Sixth implementation checkpoint (2026-12-08)

All five PR workflows passed at `731746b9f71534b3e6fbe96fac2d37ba1265936c`. The next
candidate implements optional encrypted, single-process SQLite session
and PKCE persistence, atomic snapshots, exclusive writer ownership and
fail-closed refresh rotation. It preserves the loopback-only trust
boundary. Native browser SSE snapshots support Chat/Compare and agent
run updates, bounded reconnection and online identity/workspace
reauthorization. The new Python launcher starts the web and private core
with readiness checks; its landing-only startup/shutdown passed locally.
A separate Python Playwright browser check is wired into Python CI.
Thirty-two isolated HTTP tests passed locally; local Chromium navigation
was blocked by administrator policy, and exact-head CI is pending.
No production HTTPS, multi-worker sessions, live inference, hosted
changes, merge, or TypeScript deletion is claimed. Existing application
and shared TypeScript packages are preserved until their replacements
have verified parity.

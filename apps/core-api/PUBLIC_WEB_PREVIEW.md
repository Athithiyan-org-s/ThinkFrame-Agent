# Python web migration preview

Status: **Implemented candidate, not full parity or production acceptance.**

The independent Python web entrypoint uses the existing pinned Python
requirements. It does not mount the private core API and does not forward
requests to legacy Next.js. The older landing-only preview is retained
for rollback.

## Windows PowerShell local development

Run from the repository root, with disposable local Supabase already
running and its public/anon key available. Never use a service-role key.

Create the virtual environment once from `apps/core-api` and install
the pinned requirements:

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-web.txt
```

In the first terminal:

```powershell
cd apps/core-api
$env:SUPABASE_URL = "http://127.0.0.1:55433"
$env:SUPABASE_PUBLIC_KEY = "<local public key>"
$env:PYTHON_DASHBOARD_READS_ENABLED = "true"
$env:PYTHON_WORKSPACE_READS_ENABLED = "true"
# Enable mutations only against disposable local data when needed:
# $env:PYTHON_CORE_WRITES_ENABLED = "true"
# $env:PYTHON_WORKSPACE_MUTATIONS_ENABLED = "true"
.\.venv\Scripts\python.exe -m uvicorn main:app --host 127.0.0.1 --port 8000 --no-access-log
```

In the second terminal, using the same Python environment and local
Supabase URL and public key:

```powershell
cd apps/core-api
$env:PYTHON_WEB_ORIGIN = "http://127.0.0.1:8010"
$env:PYTHON_WEB_CORE_URL = "http://127.0.0.1:8000"
$env:SUPABASE_URL = "http://127.0.0.1:55433"
$env:SUPABASE_PUBLIC_KEY = "<local public key>"
.\.venv\Scripts\python.exe -m uvicorn python_web:app --host 127.0.0.1 --port 8010 --no-access-log --no-proxy-headers
```

Open http://127.0.0.1:8010. No Node process is necessary for these routes.
Use the existing core write switches only when deliberately testing
profile or workspace mutations against disposable local data. The
public web app does not bypass core feature flags.

## Routes implemented

- Landing page, logo, stylesheet, liveness.
- Sign-in, sign-up, PKCE confirmation callback, recovery request,
  recovery-only password update, and sign-out.
- Protected dashboard, profile read/update, workspace list/create/detail.
- Active workspace selection scoped to the current session and revalidated
  against current membership on every dashboard load.
- Workspace and organization settings read/update; owner/admin team list,
  permitted member role changes and explicitly confirmed removal. The core
  and RLS remain the final authority. No automatic retries for mutations.
- Python-rendered Chat/Compare, Agent Studio, Knowledge and memory, Model Hub,
  Gemini credential settings, workspace activity and usage; all call explicit
  private core contracts with the caller's access token.
- Synthetic Chat/Compare/Agent/Knowledge execution remains CI-only, gated
  by the same disposable runner and loopback conditions as the private core.
- Live Gemini inference remains disabled; the BYOK settings only manage
  credential status and revision-bound save/disconnect. The legacy read-only
  catalog is available only with its explicit switches and BYOK disabled.
- Account settings, appearance preference, profile JSON preferences, help,
  and caller-owned avatar upload/read/remove with existing storage lifecycle RPCs.
- Optional local invitation management: create, list, rotate, revoke, accept
  and decline. Set `PYTHON_WEB_INVITATIONS_ENABLED=true` only with disposable
  data. Manual invitation links are returned once; no email delivery occurs.
- Caller-bound access tokens to the existing private Python core.
- Opaque, process-local browser session cookies, verified identity on each
  protected access, serialized refresh, bounded form bodies and responses,
  same-origin CSRF checks, escaped HTML and no private core route exposure.

## Separate container

From apps/core-api:

```sh
docker build -f Dockerfile.public-web -t thinkframe-web-preview .
docker run --rm -p 127.0.0.1:8010:8010 thinkframe-web-preview
```

This command runs the landing and public pages only; protected operations
require the configured local Auth and core services. Container loopback
does not refer to the Windows host. Native Python is the supported
integrated local preview; a container networking and durable session
design is still required before deployment. Never publish this image to
a public interface.

## Validation and limitations

The preceding checkpoint `ecb293d5479cceafec94b5eef3393762801fdac9`
passed all five PR workflows on 2026-12-08:
[Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47991521216),
[Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47991521225),
[Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47991521237),
[Go](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47991521288),
and [runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47991521210).

The current workspace extension passed 12 isolated HTTP tests under
Python 3.13.5, FastAPI 0.128.2, HTTPX 0.28.1 and pytest 9.0.2, including
foreign-workspace rejection, session-local selection, settings payload
validation, and member mutation safeguards. The disposable integration
script now checks selection plus settings/team reads. Fresh pinned CI
and real browser visual parity remain unverified for the new checkpoint.
No hosted account, email, or database was accessed.

By default session storage is bounded in-process memory. Optional encrypted
restart persistence is described below.
This preview intentionally accepts only explicit loopback HTTP origins.
Cookies are HttpOnly and SameSite=Lax, but the preview is not an HTTPS
production session design. PKCE requires the originating browser and
expires locally after 15 minutes. Email redirect allowlists and real
confirmation/recovery/resend behavior require separate acceptance.

Remaining: real invitation email and hosted acceptance, avatar lifecycle
acceptance with real disposable storage, full team, settings and AI UI
parity, full browser parity and production streaming acceptance, full
organization activity/usage pagination, durable production sessions,
tooling replacement and TypeScript removal. The legacy web
remains available and is not removed or silently used by the preview.

## AI UI migration checkpoint

The preceding workspace checkpoint `dd82376ea3e0a65ad0d69d721c48eae421689473` passed all five
[PR Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47993937608),
[Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47993937567),
[Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47993937748),
[Go](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47993937666) and
[runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47993937705) workflows.

The new Python web AI route module passed 19 isolated HTTP test functions
(including the existing 12). The code and tests were compiled locally under
Python 3.13.5 with FastAPI 0.128.2, HTTPX 0.28.1, and pytest 9.0.2; source
blob hashes match the local files. Fresh pinned CI and real disposable
integration still need verification. At that checkpoint the Python UI supported explicit refresh only.
No hosted data or provider call was made. No TypeScript sources removed.

## Account checkpoint

25 isolated HTTP test functions passed locally, including profile preferences,
theme controls, scoped invitation creation and rotation, token acceptance,
revocation, and avatar lifecycle, uncertain outcomes and conflict handling.
The tests use synthetic transports, not hosted data. This remains a loopback
candidate; live email, storage acceptance and durable sessions are outstanding.

## Python launcher and optional persistent sessions

Run from the repository root after installing the Python web requirements
into your existing apps/core-api virtual environment:

```powershell
.\apps\core-api\.venv\Scripts\python.exe -m pip install -r apps/core-api/requirements-web.txt
.\apps\core-api\.venv\Scripts\python.exe scripts/start_thinkframe.py --landing-only
```

The landing-only mode needs no Supabase service. For the authenticated local
candidate, first start disposable local Supabase and set the local public
key and URL as shown earlier, then run:

```powershell
.\apps\core-api\.venv\Scripts\python.exe scripts/start_thinkframe.py
```

This starts the private core on 8000 and the independent web on 8010, with
readiness checks and supervised child shutdown. Explicitly use
`--enable-workspace-writes` only with disposable local data. The launcher
keeps hosted inference, legacy catalog, synthetic execution and manual
invitations disabled. Auth/account operations remain caller-scoped local
operations. Existing direct development commands retain their feature flags.
No Node project process or TypeScript compilation is needed for this path.

Optional session persistence uses AES-256-GCM and an atomic SQLite snapshot.
Configure BOTH `PYTHON_WEB_SESSION_DB` (absolute file path in a private
directory outside the repository) and `PYTHON_WEB_SESSION_KEY` (32 random
bytes encoded as 64 hexadecimal characters, supplied from your secret
store). Never put the key in Git, a command-line argument, or logs. Keep
the private directory mode 0700 on POSIX; on Windows restrict its NTFS
ACL to the service account. Never use a shared or network filesystem.
Keep the key across restarts. A second writer, bad key, or corrupt
snapshot prevents startup. Without both settings, persistence is off
(or startup fails if only one is configured).

The encrypted snapshot includes session/refresh credentials, workspace
selection and one-time PKCE flow state. Browser cookies remain opaque.
Identity and workspace authorization are still verified online. Refresh
failures with uncertain token rotation invalidate the local session.
Logout removes the persisted session. Do not restore old snapshots;
after a storage failure, invalidate old sessions and use a fresh store.
This is a single-process loopback implementation, not an HTTPS production
or horizontally scaled session service.

Native browser EventSource updates read bounded durable snapshots through
fixed workspace/run endpoints. Every subsequent poll rechecks identity
and membership. On disconnect the client reconnects to current state,
not a mutation. Refresh remains available without JavaScript. This uses
the existing disposable-only offline guard and does not enable live AI.

## Session and streaming checkpoint

All five PR workflows passed on the preceding account checkpoint
`731746b9f71534b3e6fbe96fac2d37ba1265936c`. The new changes passed 32 isolated HTTP tests, including
restart/refresh/logout, wrong-key/tamper rejection, PKCE single use,
streaming and revocation. The landing-only launcher and child shutdown
passed a live loopback HTTP smoke. The local Chromium browser acceptance
attempt was blocked by the environment policy (ERR_BLOCKED_BY_ADMINISTRATOR);
a dedicated Python Playwright browser CI job is added and must pass.
Local package versions differ from the pinned candidate. Fresh CI,
real storage/email acceptance, production HTTPS/distributed session
coordination, remaining UI/contract parity, and TypeScript elimination
remain outstanding.

## Python-first account consolidation

Under ADR-010, necessary TypeScript clients remain supported. Both the
Python web and opt-in Next.js avatar mutations now use the shared
Python account service. Next.js retains browser multipart handling and
signed URL reads. See the [core API guide](README.md) for the private
transport switches. Existing fallback behavior is preserved when the
switch is off; no write is retried against another backend.

This change is implemented, not verified. No tests or manual CI checks
were performed during this migration.

Invitation issuance, rotation, revocation and responses now also use
the shared Python invitation service. The standalone local preview
still uses manual links and does not send email. The retained web
client may use the optional private Python delivery adapter described
in the core API guide. This implementation has not been verified.

## Optional direct TLS runtime (implementation checkpoint)

The default remains the loopback HTTP runtime. An explicitly configured
standalone Python web listener can use HTTPS by setting
`PYTHON_WEB_HTTPS_ENABLED=true`, a canonical HTTPS `PYTHON_WEB_ORIGIN`,
an HTTPS Supabase origin and a public key. The private core still listens
on loopback. An absolute encrypted session database outside the repository
or container code directory, a private directory, and the existing
256-bit session encryption key are mandatory in this mode.

Run the listener only with an operator-provisioned certificate and key,
one worker, access logs disabled, and proxy headers disabled. Example
operator command (replace all placeholders, do not commit certificates):

```sh
python -m uvicorn python_web:app --host <approved-bind-address> --port <tls-port> --workers 1 --ssl-certfile <certificate-path> --ssl-keyfile <private-key-path> --no-access-log --no-proxy-headers
```

Configure the HTTPS origin including any non-default port, and allow its
exact `/auth/callback` in the existing Auth redirect configuration. The
application rejects mismatched host or transport scheme, sets Secure,
HttpOnly, host-only cookies, sends HSTS, and preserves exact-origin/CSRF
validation. No plaintext proxy-forwarding mode is supported.

When invitations are explicitly enabled in TLS mode, creation and rotation
require the shared Python email service in required mode and an invitation
application origin equal to the configured web origin. Raw invitation
tokens are not displayed. Local HTTP invitation behavior is unchanged.

This is a single-worker TLS implementation, not a distributed production
session system. The encrypted snapshot's exclusive process lock is kept;
do not use a shared filesystem or multiple Python web replicas with it.
The retained Next.js/Supabase browser authentication remains available for
deployments needing its existing session integration. No deployment,
certificate generation, email delivery, test, validation build or manual
CI check was performed.

## Shared Python web sessions (same-host workers)

The direct TLS runtime can optionally use a new absolute
`PYTHON_WEB_SESSION_SHARED_DB` path instead of `PYTHON_WEB_SESSION_DB`.
Use a private directory outside the code tree, the same
`PYTHON_WEB_SESSION_KEY` and configured HTTPS origins for every worker,
and a local filesystem (not NFS or a network share). Keep the old
single-process snapshot path separate. Do not set both paths.
The new store uses per-record AES-GCM, bounded records and expiration,
atomic one-time PKCE flows, short SQLite transactions and fenced
per-session leases. A refresh-pending marker is committed before the
remote rotation, so a lost lease or crashed worker cannot replay a
refresh token. Sign-out removes the record atomically and a stale
worker cannot recreate it. Existing cookie and CSRF behavior is
unchanged. The store does not use service-role credentials.

This supports same-host multiple Python processes. It is not a
multi-host session cluster; the retained browser SDK remains the
supported compatibility path for that deployment topology. For the
new store, configure an isolated direct TLS listener with multiple
workers only after owner acceptance; the default local launcher is
unchanged. No runtime was started and no tests or validation were run.

### Hosted invitation configuration update

The standalone HTTPS web delegates hosted invitation operations to the private Python core. Configure the fixed email-provider key, sender, required delivery mode and exact HTTPS application origin on the core only, together with its existing write and invitation switches. Keep `PYTHON_WEB_INVITATIONS_ENABLED=true` on the web. Local manual preview remains unchanged. See [hosted invitation activation](README.md#hosted-invitation-activation-and-python-primary-deployment-configuration) for the explicitly authorized launcher profile; no automatic hosted email or network exposure is enabled.

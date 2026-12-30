# Client Architecture

Status: Mandatory target under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md); native clients staged for Phase 20.

Web: Next.js App Router + React + TypeScript. Server Components for server-rendered data; Client Components for interaction/browser APIs. Route Handlers are versioned BFF. Server-only boundaries guard secrets. Chat streams normalized events; persisted state is server truth.

Share API contracts, validation schemas, domain types/utilities, capability metadata, typed API client and platform-independent logic. Do not force DOM components into native clients or browser APIs into workers.

Desktop: Tauri 2 web shell with narrow allowlisted native bridge for notifications, file dialogs, secure settings, local AI and (later) isolated computer-use. No generic shell/unrestricted filesystem/network. Capabilities per window and native input validation.

Mobile: Swift/SwiftUI on Apple; Kotlin/Jetpack Compose on Android. Shared contracts/services only. Secure session storage, push, files, voice, monitoring and approval actions. Offline drafts only; sensitive actions online and policy-checked. Validate native dependencies when Phase 20 starts.

Versioned HTTPS API through Go ingress; internal gRPC to Python. Realtime notifies; clients fetch authorized state. Never expose provider/privileged DB keys. Accessibility: keyboard, screen reader, touch targets, contrast, theme, reduced motion and loading/empty/error/offline/partial/cancel states.

## Official web runtime and compatibility inventory

Start one Next.js listener and one private FastAPI listener. The browser uses
same-origin routes. Next.js verifies the Supabase user and forwards the
matching session bearer to fixed core endpoints. Python and caller-scoped
database and Storage policies authorize domain operations. Workers keep their
own credentials, leases, quotas and approval gates.

| Python compatibility surface | Official dashboard path or BFF | Authority and behavior |
| --- | --- | --- |
| `python_web.py`, `web_auth.py`, encrypted session stores | Login, signup, resend, forgot/reset, `/auth/callback`, `/auth/signout`, `/api/auth/session` | Supabase Auth and PKCE. Next.js handles session cookies and refresh. Compatibility sessions stay with their original store. |
| Profile, avatar, account preferences, help | Profile, Account Settings and Help, `/api/profile` and avatar route | Core profile and avatar APIs use the caller's RLS and Storage authority. Theme selection stays in the browser. |
| Dashboard, workspace switch, team and invitations | Dashboard, Workspaces, Team and `/invite/accept` | Private workspace, membership, invitation and activity operations. Writes require the selected gates. |
| Gemini key save, verification, rotation and disconnect | AI Settings, `/api/ai/gemini-connection` | Python BYOK broker. Model catalog and preference routes use Python when enabled by provider policy. |
| Chat, comparison, context, agents, teams and run events | Chat, Compare, Agents, Agent Teams and Local AI | Gemini, local and isolated offline BFF commands select their respective Python APIs and bounded streams. |
| Knowledge, memory, research, coding, documents and data | Knowledge and productivity modules | Python knowledge and local command services enforce membership, retrieval permissions and model availability. |
| Workflows, scheduled runs, approvals and external actions | Workflows, Approvals, project library and artifact delivery | Fixed Python workflow, schedule, approval and library commands retain independent consent, grant checks and fenced dispatch. |
| Creative media, private files, renders and speech | Creative and Media, `/api/ai/workflows`, `/api/ai/media-file` | Python owns jobs, file reservations and caller-scoped Storage transfers. Editing and previews run in the browser. |
| Compute policy, billing, usage and organization activity | Dashboard usage controls, Activity, workspace and organization BFF routes | Python execution-policy, billing, scoped usage and activity APIs. |
| Public landing page and assets | `/` in Next.js | The official landing page resolves within the Next.js application. |

The compatibility launcher preserves independent Python sessions, hosted TLS
and historical client entry points. Direct a user to port 3000 for the
official dashboard. Keep the private core and operator listeners off public
browser forwards. Local BYOK management does not enable hosted inference.

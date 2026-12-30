# PR 90 continuation files

Source changes after 714ee61. The [integration record](INTEGRATION_IMPLEMENTATION.md) explains each commit.

## Gemini credential and model-list verification · source-only increment

- `apps/core-api/gemini_byok.py`
- `apps/core-api/main.py`
- `apps/core-api/openapi.json`
- `apps/web/src/server/ai/gemini-connection.ts`
- `apps/web/src/app/api/ai/gemini-connection/route.ts`
- `apps/web/src/app/app/ai-settings/gemini-connection-form.tsx`
- `supabase/migrations/20261214066000_gemini_credential_verification.sql`
- `docs/PHASE06_PROVIDER_GATEWAY.md`
- `docs/migration/INTEGRATION_IMPLEMENTATION.md`
- `docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md`

## b689f86 Bind saved objectives to visible document revisions and memory digests at worker authorization

- `apps/core-api/local_api.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `supabase/migrations/20261213105000_local_knowledge_references.sql`

## 179974e Fence local specialist claims and recover committed replies across coordinator leases

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/specialist_worker.py`
- `compose.specialists.yaml`
- `supabase/migrations/20261213104000_local_specialist_leases.sql`

## e2f8e66 Bind optional GitHub public profile OAuth to workspace, verified actor and private Vault broker

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/github_profile.py`
- `apps/core-api/grpc_bridge.py`
- `apps/core-api/main.py`
- `apps/web/src/app/api/ai/github/callback/route.ts`
- `apps/web/src/app/api/ai/github/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/github-profile.tsx`
- `apps/web/src/components/app-shell/integrations-workspace.tsx`
- `apps/web/src/server/ai/github-profile.ts`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261213103000_github_profile_connections.sql`

## 428f8c4 Coordinate CUDA workloads and isolate service secrets, logs and backup scheduling

- `apps/core-api/gemini_byok.py`
- `apps/core-api/gemini_live_worker.py`
- `apps/core-api/runtime_vault.py`
- `compose.gemini-secrets.yaml`
- `compose.gpu-lock.yaml`
- `compose.production-ops.yaml`
- `compose.training-lock.yaml`
- `infra/systemd/thinkframe-backup.service`
- `infra/systemd/thinkframe-backup.timer`
- `services/local-inference/Dockerfile`
- `services/local-inference/entrypoint.sh`
- `services/model-training/.dockerignore`
- `services/model-training/Dockerfile`
- `services/model-training/Dockerfile.inference`
- `services/model-training/admission.py`
- `services/model-training/serve.py`
- `services/model-training/train.py`

## f488bd1 Carry authorized workflow evidence into local objectives and add on-device media operations

- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/tool_registry.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `native/desktop/index.html`
- `native/desktop/src-tauri/src/main.rs`
- `native/desktop/src/main.ts`
- `services/tool-sandbox/src/media.rs`

## 727792e Apply workspace daily admissions atomically and report retained job outcomes

- `apps/core-api/grpc_bridge.py`
- `apps/core-api/main.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/app/api/ai/execution-policy/route.ts`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/components/app-shell/workspace-usage.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261213102000_workspace_execution_limits.sql`

## 0789608 Version private project assets and support workspace template publication and installation

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/grpc_bridge.py`
- `apps/core-api/library_api.py`
- `apps/core-api/main.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/components/app-shell/project-library.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/library.ts`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261213101000_workspace_library.sql`

## 5e99911 Index bounded CSV and JSON documents and show live task states on Apple and Android

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`
- `packages/contracts/src/knowledge.ts`

## 172bda5 Permit bounded specialist delegation and one-shot local answer tool grants

- `apps/core-api/local_agent.py`
- `apps/core-api/local_api.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/answer-tool.tsx`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`

## 3322d5d Drive hosted objectives from receipt-gated Gemini jobs and shared adaptive plans

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/local_agent.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `supabase/migrations/20261213100000_gemini_objective_dependencies.sql`

## ec63f1e Reserve private workspace media slots with RLS and manage uploads, exports and removal

- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_api.py`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`
- `supabase/migrations/20261213112000_private_media_storage.sql`

## f35ce8b Offer authorized local synthesis of released Gemini evidence and native knowledge selection

- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## bc0b3a7 Provide opt-in monthly workspace statements backed by independent zero-cost receipts

- `apps/core-api/grpc_bridge.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/app/api/ai/workspace-statement/route.ts`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261213111000_workspace_statements.sql`

## c87bce6 Organize retained Gemini requests and resume adaptive plans through the compatibility web UI

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `supabase/migrations/20261213110000_gemini_history_index.sql`

## 9047fc0 Expose receipt-gated hosted objectives and per-step consent on SwiftUI and Compose

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 83bd34c Scope full text, vector and agent retrieval to private knowledge collections under RLS

- `apps/core-api/knowledge_api.py`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `packages/contracts/src/knowledge.ts`
- `supabase/migrations/20261213114000_knowledge_collections.sql`

## e1edaea Share delegated plan expansion across released Gemini steps and local checkpoints

- `apps/core-api/gemini_objective.py`
- `apps/core-api/local_agent.py`

## 6ad6419 Lease opted-in GitHub profile reads and admit signed replay-bounded public push hints

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/github_profile.py`
- `apps/core-api/github_sync.py`
- `apps/web/src/app/api/ai/github/push/route.ts`
- `apps/web/src/app/api/ai/github/route.ts`
- `apps/web/src/components/app-shell/github-profile.tsx`
- `apps/web/src/server/ai/github-profile.ts`
- `compose.github-profile.yaml`
- `supabase/migrations/20261213113000_github_profile_sync.sql`

# Implementation after 967fa29

## 47ac639 Group retained Gemini turns and bind edits, continuations and regeneration to the authorized connection across clients

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261213120000_gemini_threads.sql`

## f80e3ac Dispatch approved adaptive local objectives from completed interval and event workflow nodes

- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `compose.local-ai.yaml`
- `supabase/migrations/20261213121000_scheduled_objectives.sql`

## b7aa3c4 Fence hosted objective cancellation, retain dispatch slots and reassign incomplete released work with fresh consent

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261213122000_objective_control.sql`

## 2cd99e1 Extract bounded DOCX and ODT body text for review in Knowledge and Chat before ingestion or consent

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `packages/contracts/src/knowledge.ts`

## 40016b7 Consume caller-selected Rust tool grants only at the first matching specialist and journal prompt-free activity

- `apps/core-api/local_agent.py`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/answer-tool.tsx`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `supabase/migrations/20261213123000_local_tool_activity.sql`

## e07d4d8 Defer workspace helper import until knowledge response models are loaded

- `apps/core-api/knowledge_api.py`

## 8050a05 Add workspace project boards, assignments and revocable exact-version sharing to productivity studios

- `apps/core-api/library_api.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/project-board.tsx`
- `apps/web/src/components/app-shell/project-library.tsx`
- `apps/web/src/lib/library.ts`
- `supabase/migrations/20261213124000_project_boards.sql`

## 1db1d8f Edit private media and render bounded PCM clips in a cancellable background worker

- `apps/web/public/pcm-worker.js`
- `apps/web/src/components/app-shell/media-editor.tsx`

## ef3ff27 Package Next browser BFF behind HTTPS, wire Terraform schedule gates and add immutable archive replication

- `apps/web/Dockerfile`
- `apps/web/Dockerfile.dockerignore`
- `apps/web/next.config.ts`
- `compose.production-browser.yaml`
- `infra/backup/replicate-encrypted.sh`
- `infra/edge/browser.cfg`
- `infra/systemd/thinkframe-archive.service`
- `infra/systemd/thinkframe-archive.timer`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`

## 0e960d6 Offer consent-bound Gemini alternatives within separately granted models and fresh free evidence

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_runtime.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `compose.gemini-routing.yaml`
- `supabase/migrations/20261213125000_gemini_route_grants.sql`

## c875fbf Issue immutable owner-authorized closed-period reporting documents from verified zero-cost receipts

- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `supabase/migrations/20261213130000_reporting_documents.sql`

## a0dc6ed Connect bounded public GitHub repository metadata to consented local research without forwarding tokens

- `apps/core-api/github_profile.py`
- `apps/web/src/app/api/ai/github/route.ts`
- `apps/web/src/components/app-shell/github-profile.tsx`
- `apps/web/src/server/ai/github-profile.ts`

## d933320 Persist restricted role sets and shared token and concurrency ceilings across local agents and installed presets

- `apps/core-api/library_api.py`
- `apps/core-api/local_agent.py`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/lib/library.ts`
- `apps/web/src/lib/local-ai.ts`
- `supabase/migrations/20261213131000_agent_policy.sql`

## df9c139 Stream autonomous local synthesis through Chat and fence interrupted planning before generation

- `apps/core-api/local_agent.py`
- `apps/core-api/local_token_stream.py`
- `apps/web/src/app/api/ai/local-stream/route.ts`
- `apps/web/src/lib/local-token-stream.ts`

## 4a72b7a Reuse the governed SDK for local text steps and expose configured llama.cpp and Transformers deployment metadata

- `apps/core-api/agent_sdk.py`
- `apps/core-api/local_agent.py`
- `apps/core-api/local_api.py`
- `apps/web/src/components/app-shell/integrations-workspace.tsx`
- `apps/web/src/lib/local-status.ts`
- `compose.cuda.yaml`
- `compose.local-ai.yaml`
- `compose.torch-ai.yaml`
- `compose.torch-cuda.yaml`

## 4d4e7d4 Allow opt-in atomic local recovery only for failed Gemini roots with no reservation or dispatch

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `compose.hybrid-recovery.yaml`
- `supabase/migrations/20261213132000_local_recovery.sql`

## 28807ff Edit dependency graphs visually and execute independent workflow nodes in bounded waves with typed conditions

- `apps/core-api/workflow_runtime.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `supabase/migrations/20261213133000_workflow_literals.sql`

## c5a60cd Expose approved workspace destinations and confirmed local browser data removal from the Tauri launcher

- `native/desktop/src-tauri/src/main.rs`
- `native/desktop/src/main.ts`

## 139b3d0 Connect launcher destinations and local data confirmation controls

- `native/desktop/index.html`

## 098108c Apply labels to retained conversation siblings with stale membership protection and inherit on new turns

- `apps/core-api/gemini_chat_contracts.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `supabase/migrations/20261213134000_conversation_labels.sql`

## cfb0ac5 Bring Gemini release comparison, consented alternate routing and bounded file attachments to mobile and target Mac Catalyst

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/project.yml`

## 71ad8fd Bind external artifact delivery to saved content, distinct admin approval, author release and a single fenced HTTPS attempt

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/artifact_dispatch.py`
- `apps/core-api/library_api.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/artifact-delivery.tsx`
- `apps/web/src/components/app-shell/project-library.tsx`
- `apps/web/src/lib/library.ts`
- `compose.artifact-delivery.yaml`
- `supabase/migrations/20261213135000_artifact_dispatch.sql`

## 0144386 Extract text PDF attachments through a networkless Rust and Poppler process for Knowledge and Chat

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `compose.pdf.yaml`
- `services/pdf-preview/Dockerfile`
- `services/pdf-preview/main.rs`

## c92389d Accept bounded PDF preview commands at the browser session boundary

- `packages/contracts/src/knowledge.ts`

## 2b878f3 Adopt only unclaimed specialist assignments across coordinator leases without resetting budgets or deadlines

- `apps/core-api/local_run_worker.py`
- `apps/core-api/specialist_worker.py`
- `compose.specialists.yaml`
- `supabase/migrations/20261213140000_specialist_adoption.sql`

## bd71dc4 Share adaptive intake and evidence revision between local and hosted objectives while retaining original replay rules

- `apps/core-api/gemini_objective.py`
- `apps/core-api/local_agent.py`

## 592a5d3 Render bounded local WebM clips, captions and title cards with cancellation and private artifact storage

- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/video-export.tsx`

## ed83394 Support board-scoped suggested edits with version checks and author-controlled acceptance into the artifact library

- `apps/core-api/library_api.py`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/project-board.tsx`
- `apps/web/src/lib/library.ts`
- `supabase/migrations/20261213141000_project_edits.sql`

## 03117d9 Apply monthly workspace and daily member admission ceilings and report local token use by role

- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/app/api/ai/execution-policy/route.ts`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `supabase/migrations/20261213142000_capacity_policy.sql`

## 27ab64c Resume scheduled workflows after adaptive objectives with consented Rust answer processing and durable event receipts

- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `supabase/migrations/20261213143000_objective_results.sql`

## 9380fba Gate local token streams, specialists and direct calls on a pinned workspace model inventory and digest-specific listener alias

- `apps/core-api/.dockerignore`
- `apps/core-api/Dockerfile`
- `apps/core-api/local_api.py`
- `apps/core-api/local_inference.py`
- `apps/core-api/local_registry.py`
- `apps/core-api/local_token_stream.py`
- `apps/web/src/components/app-shell/integrations-workspace.tsx`
- `apps/web/src/lib/local-status.ts`
- `compose.model-registry.yaml`
- `services/local-inference/entrypoint.sh`
- `services/model-training/serve.py`

## f84d18b Reject mismatched compute profiles before model startup or transferring workspace prompts

- `apps/core-api/local_inference.py`
- `apps/core-api/local_token_stream.py`
- `compose.model-registry.yaml`
- `services/local-inference/entrypoint.sh`
- `services/model-training/serve.py`

## 9ddee9c Wire isolated PDF, digest-bound model registry and distributed specialist options into Terraform

- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`

## f7230c7 Record Gemini dispatch-to-first-text and stream duration with the held answer and release only alongside verified usage

- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_chat_worker.py`
- `apps/core-api/gemini_runtime.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261213144000_gemini_stream_timings.sql`

## 8a55358 Expose sandbox capabilities and add one-use local line comparison for documents, code and workflow branches

- `apps/core-api/local_api.py`
- `apps/core-api/tool_registry.py`
- `apps/core-api/workflow_api.py`
- `apps/web/src/components/app-shell/answer-tool.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/lib/workflows.ts`
- `services/tool-sandbox/src/diff.rs`
- `services/tool-sandbox/src/main.rs`
- `supabase/migrations/20261213145000_line_diff_grants.sql`

## b6566e6 Add explicit native hybrid consent, bound local recovery reads and stop propagation to objective activity

- `native/android/app/build.gradle.kts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Config.xcconfig`
- `native/apple/Info.plist`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 8d1d43e Expose durable role, parallelism, support token and knowledge collection choices on SwiftUI and Compose clients

- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## 3d7a86e Integrate retained conversation search, pinning, archive and revision-safe group edits on both native clients

- `native/android/app/src/main/java/com/thinkframe/mobile/ConversationIndex.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/ConversationIndex.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 48f7106 Delete settled retained conversations atomically with explicit membership confirmation and protected usage evidence

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `supabase/migrations/20261213150000_forget_conversation.sql`

## ba43a97 Confirm stamped group deletion and clear stale Gemini context on Apple and Android

- `native/android/app/src/main/java/com/thinkframe/mobile/ConversationIndex.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/ConversationIndex.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## a9276c1 Bind scheduled answer tools to retained job lifetime and reauthorize the schedule at use

- `supabase/migrations/20261213151000_answer_lifetime.sql`

## f0e0e13 Review signed delivery payloads and authorize or revoke exact versions on native clients

- `native/android/app/src/main/java/com/thinkframe/mobile/ApprovalPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/DeliveryPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/ApprovalView.swift`
- `native/apple/Sources/DeliveryView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 357952c Connect native workspace projects to versioned assignments and shared studio artifacts

- `native/android/app/src/main/java/com/thinkframe/mobile/Boards.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/apple/Sources/Boards.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## f4a7e12 Route private Gemini context through adaptive intake and use released finish reasons for new plans

- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_context.py`
- `apps/core-api/gemini_objective.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-context-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`

## 07ecfe9 Preview PDF and office files in both native chats with separate extraction and Gemini consent

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 8dab3eb Bind one local research role to a reviewed GitHub public metadata snapshot and journal its read

- `apps/core-api/github_profile.py`
- `apps/core-api/local_api.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/github-profile.tsx`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/server/ai/github-profile.ts`
- `supabase/migrations/20261213152000_repository_read_activity.sql`

## cf4e4a8 Compose scheduled local objectives and pure tool branches through atomic PostgreSQL admissions

- `apps/core-api/local_run_worker.py`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `supabase/migrations/20261213153000_adaptive_branches.sql`

## 164ae94 Set up GitHub Codespaces and Actions environments

- `.devcontainer/Dockerfile`
- `.devcontainer/devcontainer.json`
- `.github/workflows/environment-bootstrap.yml`
- `docs/DEVELOPMENT_SETUP.md`
- `docs/ENVIRONMENT_VARIABLES.md`
- `docs/GITHUB_ENVIRONMENTS.md`
- `scripts/bootstrap-codex-cloud.sh`

## 5da4a5a Transcribe private WAV recordings through fenced jobs and an offline Wav2Vec2 CPU service

- `apps/core-api/Dockerfile`
- `apps/core-api/durable_worker.py`
- `apps/core-api/speech_worker.py`
- `apps/core-api/worker_observability.py`
- `compose.speech.yaml`
- `services/model-training/Dockerfile.inference`
- `services/model-training/speech.py`
- `supabase/migrations/20261213154000_local_speech.sql`

## 7a9a489 Expose scoped transcription submission, cancellation, erasure, history and export in Media Studio

- `apps/core-api/workflow_api.py`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/speech-jobs.tsx`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`

## 234e42f Register the caller-scoped adaptive schedule and private speech RPCs

- `apps/core-api/offline_api.py`

## a47d8df Add owner-authored seat pricing scenarios and audited pro forma records without payment activation

- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/app/api/ai/workspace-statement/route.ts`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `supabase/migrations/20261213155000_internal_quotes.sql`

## 10826ec Reassign abandoned specialist reservations before releasing input or starting inference

- `apps/core-api/specialist_worker.py`
- `supabase/migrations/20261213160000_specialist_reservations.sql`

## 382de29 Expose private speech metrics and provision optional loopback Next and speech services in Terraform

- `apps/core-api/ops_dashboard.py`
- `compose.metrics.speech.yaml`
- `docs/operations/POLYGLOT_RUNTIME_RUNBOOK.md`
- `infra/terraform/local/README.md`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/speech.tf`
- `infra/terraform/local/variables.tf`

## 2003e77 Exclude attached evidence from intake, collapse redundant assignments and reclaim measured support tokens

- `apps/core-api/gemini_context.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/local_agent.py`

## 933e0ae Manage private documents, indexing, collections, passage citations and expiring memories from mobile

- `native/android/app/src/main/java/com/thinkframe/mobile/KnowledgePanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/KnowledgeView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## 483d87a Connect five native studios to adaptive local execution, cited results and versioned artifact editing

- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/Studios.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## 92c6a5c Bind alternate Gemini consent to current grants and rank eligible ties by released stream latency

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261213161000_route_observations.sql`

## 15143af Preview exact Gemini evidence before local transfer and isolate its objective for planning

- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`

## e9ceffe Preview, confirm and submit released comparison evidence to local teams on mobile

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/LocalSynthesis.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/LocalSynthesis.swift`
- `native/apple/Sources/NativeAPI.swift`

## de0278d Enforce owner-managed role restrictions on new durable admissions with a revisioned administrator view

- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/app/api/ai/execution-policy/route.ts`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `supabase/migrations/20261213162000_role_admission.sql`

## b7c3adb Bring project administration, exact version sharing and proposal review to SwiftUI and Compose

- `native/android/app/src/main/java/com/thinkframe/mobile/Boards.kt`
- `native/apple/Sources/Boards.swift`
- `native/apple/Sources/Studios.swift`

## ac0068f Join independently scheduled outputs by occurrence with bounded, all-success local fan-in

- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `supabase/migrations/20261213163000_schedule_joins.sql`

## bbda58c Review and confirm private document and memory context for native Gemini chat and objectives

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateContext.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/PrivateContext.swift`

## 7869c1e Reserve attached evidence for specialists and synthesis within the existing context ceiling

- `apps/core-api/local_agent.py`

## aa7206b Extract English PNG scans in the isolated Rust converter for Knowledge and chat attachments

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `compose.pdf.yaml`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `services/pdf-preview/Dockerfile`
- `services/pdf-preview/main.rs`

## 00d48b5 Generate editable poster and score drafts with local creative agents and render private PNG and PCM assets

- `apps/web/public/pcm-worker.js`
- `apps/web/src/components/app-shell/media-composer.tsx`
- `apps/web/src/components/app-shell/media-editor.tsx`

## 607fee6 Reallocate unused planning calls to local deliverables and nested delegation within four inferences

- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/web_ai.py`
- `apps/core-api/web_stream.py`
- `apps/web/src/lib/local-ai.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/NativeAPI.swift`

## ad6dad3 Edit, install and run saved agent and workflow templates on Apple and Android

- `apps/web/src/components/app-shell/local-workspace.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/Templates.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/Templates.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## e3f6cae Expose scoped schedule authorization, objective branches, controls and trigger receipts to both mobile clients

- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/Schedules.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/Templates.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/Schedules.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## b1a69c5 Define dedicated production Docker Terraform stack with Next, Go, mTLS gRPC, private metrics and TLS edge

- `infra/terraform/production/README.md`
- `infra/terraform/production/main.tf`

## f3f7ef2 Route workspace reads through Go while retaining core-only browser session commands

- `apps/web/src/server/python-core.ts`
- `apps/web/src/server/workspaces/python-activity.ts`
- `apps/web/src/server/workspaces/python-dashboard.ts`
- `apps/web/src/server/workspaces/python-organization-activity.ts`
- `apps/web/src/server/workspaces/python-usage.ts`
- `infra/terraform/production/README.md`
- `infra/terraform/production/main.tf`

## 387d22d Preserve reviewed retained chats in encrypted private files with scoped text-only reimport

- `apps/web/src/components/app-shell/conversation-archive.tsx`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`

## d9ee066 Authorize one exact Crossref DOI read for a local research role with citations on web and mobile

- `apps/core-api/Dockerfile`
- `apps/core-api/local_api.py`
- `apps/core-api/public_citation.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `compose.research.yaml`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/Studios.swift`
- `supabase/migrations/20261213164000_public_citation.sql`

## e05e439 Expose scoped zero-cost receipt references and reconciliation delay on released Gemini turns

- `apps/core-api/gemini_chat_contracts.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261213165000_released_receipt.sql`

## bdd5abb Share PyTorch GPU admission across training, inference and an isolated CUDA speech profile

- `compose.speech-cuda.yaml`
- `services/model-training/README.md`
- `services/model-training/admission.py`
- `services/model-training/serve.py`
- `services/model-training/speech.py`
- `services/model-training/train.py`

## 7175461 Isolate operator reconciliation credentials and reject overlapping runtime authority and ambiguous receipt inputs

- `compose.reconciliation.yaml`
- `scripts/Dockerfile.reconciliation`
- `scripts/reconcile_gemini_chat.py`

## fd4a1ea Surface job performance, workspace limits, free reporting and governance history on native clients

- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/Administration.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## dd57a59 Connect private Supabase media storage and bounded speech jobs to both native apps

- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `native/apple/Sources/MediaLibrary.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## fae6801 Fence Apple refresh rotation across sign-out and connect native account help to approved browser routes

- `native/android/app/build.gradle.kts`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Config.xcconfig`
- `native/apple/Info.plist`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## da97b9b Read and save authenticated conversation files on Apple and Android with scoped text-only draft reuse

- `native/android/app/src/main/java/com/thinkframe/mobile/ConversationFiles.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/ConversationIndex.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/apple/Sources/ConversationFile.swift`
- `native/apple/Sources/ConversationIndex.swift`
- `native/apple/Sources/GeminiView.swift`

## ae4d0dc Recognize textless PDFs through a bounded opt-in raster pass in the isolated Rust parser

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `compose.pdf.yaml`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/apple/Sources/GeminiView.swift`
- `services/pdf-preview/main.rs`

## 3982a96 Persist workload-weighted specialist reservations and preserve ancestry on nested delegation

- `apps/core-api/local_agent.py`

## 0e4b03c Share Gemini context and synthesis capacity across approved sources with versioned objective replay

- `apps/core-api/gemini_agent.py`
- `apps/core-api/gemini_context.py`
- `apps/core-api/gemini_objective.py`

## 84e9838 Decode bounded private MP3 clips on-device for editing, PCM export and speech submission

- `apps/web/public/pcm-worker.js`
- `apps/web/src/components/app-shell/media-editor.tsx`

## fbe0d5c Route Python Agent Studio through adaptive intake, extend objective capacity across clients and parallelize released comparisons

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## aee377c Connect Python chat editing, governed route previews and receipt-aware comparisons to shared core commands

- `apps/core-api/web_ai.py`

## add421b Link workspace ORCID identities via scoped OAuth and select public DOIs for consented research

- `apps/core-api/Dockerfile`
- `apps/core-api/github_profile.py`
- `apps/core-api/grpc_bridge.py`
- `apps/core-api/main.py`
- `apps/core-api/orcid_profile.py`
- `apps/core-api/public_citation.py`
- `apps/web/src/app/api/ai/orcid/callback/route.ts`
- `apps/web/src/app/api/ai/orcid/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/integrations-workspace.tsx`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/components/app-shell/researcher.tsx`
- `apps/web/src/lib/orcid.ts`
- `apps/web/src/server/ai/orcid.ts`
- `compose.orcid.yaml`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261214001000_researcher_identity.sql`

## 2e7cd5c Surface scoped public researcher works in native studios without transferring browser credentials

- `native/android/app/build.gradle.kts`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/ResearcherWorks.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`
- `native/apple/Config.xcconfig`
- `native/apple/Info.plist`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ResearcherWorks.swift`
- `native/apple/Sources/Studios.swift`

## 8e94ab8 Enable owner role restrictions, closed statements and nonpayable seat estimates on Apple and Android

- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GovernanceControls.kt`
- `native/apple/Sources/Administration.swift`
- `native/apple/Sources/GovernanceControls.swift`

## 4edc08e Resume pure workflow nodes from PostgreSQL under the active job lease and immutable source digest

- `apps/core-api/tool_registry.py`
- `apps/core-api/workflow_runtime.py`
- `apps/core-api/workflow_worker.py`
- `compose.workflows.yaml`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`
- `supabase/migrations/20261214002000_workflow_progress.sql`

## 4da6d0d Present caller-scoped workflow attempts and node activity without exposing intermediate payloads

- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/Templates.kt`
- `native/apple/Sources/Templates.swift`
- `supabase/migrations/20261214003000_workflow_activity.sql`

## 8a4cca5 Stop schedules and request cancellation for retained descendants under one authorized schedule lock

- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/Schedules.kt`
- `native/apple/Sources/Schedules.swift`
- `supabase/migrations/20261214004000_schedule_halt.sql`

## b41b93a Edit private images and PCM speech clips on Apple and Android with local previews and separate save consent

- `native/android/app/src/main/java/com/thinkframe/mobile/MediaDraft.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `native/apple/Sources/MediaDraft.swift`
- `native/apple/Sources/MediaLibrary.swift`

## a24a3c0 Pair encrypted database dumps with bounded frozen media snapshots and isolated file recovery

- `infra/backup/README.md`
- `infra/backup/create-encrypted-pg-backup.sh`
- `infra/backup/media_snapshot.py`
- `infra/backup/replicate-encrypted.sh`

## 8bf9e1d Use shell continuations in the offline media recovery example

- `infra/backup/README.md`

## 1d04a55 Recover scanned pages behind selectable PDF cover sheets in the isolated parser

- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/apple/Sources/GeminiView.swift`
- `services/pdf-preview/main.rs`

## 02705f8 Schedule private workflow revisions with guided triggers, local goals and explicit review on both mobile clients

- `native/android/app/src/main/java/com/thinkframe/mobile/Schedules.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/Templates.kt`
- `native/apple/Sources/Schedules.swift`
- `native/apple/Sources/Templates.swift`

## dab3123 Bind CUDA device admission to optional physical UUIDs across llama.cpp, PyTorch inference, training and speech

- `compose.cuda.yaml`
- `compose.speech-cuda.yaml`
- `compose.torch-cuda.yaml`
- `compose.training.yaml`
- `services/local-inference/gpu_guard.cu`
- `services/model-training/README.md`
- `services/model-training/admission.py`

## 7d9fc0f Support final-block fine-tuning with frozen embeddings and bound optimizer resume provenance

- `services/local-inference/entrypoint.sh`
- `services/model-training/README.md`
- `services/model-training/checkpoint.py`
- `services/model-training/promote.py`
- `services/model-training/train.py`

## f0beaec Bind one pure Rust inspection to a durable role and exact original prompt with fenced consumption and activity

- `apps/core-api/local_api.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `compose.agent-tools.yaml`
- `supabase/migrations/20261214005000_durable_tool_grants.sql`

## 54bb946 Authorize prompt inspections on SwiftUI and Compose and scope the sandbox mount to the local coordinator

- `infra/terraform/local/main.tf`
- `infra/terraform/local/variables.tf`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## 4960bbe Page through retained schedule occurrences and scoped downstream job states from the workflow builder

- `apps/core-api/offline_api.py`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`
- `supabase/migrations/20261214006000_schedule_history.sql`

## 906794f Show retained scheduled run and branch activity in SwiftUI and Compose

- `native/android/app/src/main/java/com/thinkframe/mobile/Schedules.kt`
- `native/apple/Sources/Schedules.swift`

## 4795d17 Extract bounded XLSX cells and PPTX slides and share document previews between native Knowledge and Chat

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/KnowledgePanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/KnowledgeView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `packages/contracts/src/knowledge.ts`

## 46a4eba Capture bounded local video frames to PNG in the mobile private media editors

- `native/android/app/src/main/java/com/thinkframe/mobile/MediaDraft.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `native/apple/Sources/MediaDraft.swift`
- `native/apple/Sources/MediaLibrary.swift`

## 1bf31cd Rank authorized Gemini alternatives using comparable released token, latency and truncation evidence

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `supabase/migrations/20261214007000_comparable_routes.sql`

## 9c8c407 Checkpoint local siblings as they finish and support explicit fan-in barriers and bounded reassignment

- `apps/core-api/local_agent.py`

## 5f450be Schedule explicit hosted deliverables without a planner call and reuse released specialist evidence under per-step consent

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/local_agent.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## eba3907 Show UTC admission trends, remaining workspace capacity and near-limit warnings across admin clients

- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/apple/Sources/Administration.swift`
- `supabase/migrations/20261214008000_capacity_timeline.sql`

## 92e1fa0 Expose optional backup and archive freshness through private core metrics and the operations dashboard

- `apps/core-api/ops_dashboard.py`
- `apps/core-api/runtime_metrics.py`
- `compose.backup-metrics.yaml`
- `infra/backup/README.md`
- `infra/systemd/thinkframe-archive.service.d/freshness.conf`
- `infra/systemd/thinkframe-backup-status.conf`
- `infra/systemd/thinkframe-backup.service.d/freshness.conf`
- `infra/terraform/production/main.tf`

## 4cde119 Bring scheduled objective creation, history, node progress and confirmed role grants to the Python web client

- `apps/core-api/web_ai.py`
- `compose.agent-tools.yaml`

## ae6d057 Connect Python workspace media to private Storage and local transcripts and expose shared desktop destinations

- `apps/core-api/Dockerfile.public-web`
- `apps/core-api/public_web_assets/media-upload.js`
- `apps/core-api/python_web.py`
- `apps/core-api/web_ai.py`
- `apps/core-api/web_media.py`
- `native/desktop/index.html`
- `native/desktop/src-tauri/src/main.rs`

## 7b85440 Support explicit DataCite or Crossref role grants in Research Studio across all clients

- `apps/core-api/local_api.py`
- `apps/core-api/public_citation.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/productivity-workspace.tsx`
- `apps/web/src/lib/local-ai.ts`
- `compose.research.yaml`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/Studios.swift`
- `supabase/migrations/20261214009000_datacite_activity.sql`

## 1feda34 Connect Python studios to private revisions, project boards, template installation and explicit local execution

- `apps/core-api/Dockerfile.public-web`
- `apps/core-api/web_ai.py`
- `apps/core-api/web_library.py`

## cb13ca2 Reauthorize private Gemini excerpts at dispatch, bind model on admission and plan from the user message alone

- `apps/core-api/durable_worker.py`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_worker.py`
- `apps/core-api/gemini_context.py`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214010000_gemini_private_sources.sql`

## 8aaa1dd Scope Gemini private previews to named collections and shared semantic retrieval across clients

- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_context.py`
- `apps/core-api/knowledge_api.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/gemini-context-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateContext.kt`
- `native/apple/Sources/PrivateContext.swift`

## 4070e1d Connect reviewed text attachment previews and collection filing to Python chat, studios and durable teams

- `apps/core-api/public_web_assets/import-document.js`
- `apps/core-api/python_web.py`
- `apps/core-api/web_ai.py`

## 1aaa2d2 Isolate optional loopback browser TLS, scoped citation adapters, ORCID credentials and private media in Terraform

- `infra/edge/local-browser.cfg`
- `infra/terraform/local/README.md`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/research.tf`
- `infra/terraform/local/speech.tf`

## 9b68b58 Expose digest-bound artifact review, independent approval, author release and revocation in Python web

- `apps/core-api/web_ai.py`
- `apps/core-api/web_library.py`
- `compose.artifact-delivery.yaml`

## ec3acb6 Define an opt-in Terraform worker for independently approved artifact deliveries with private file mounts

- `infra/terraform/local/README.md`
- `infra/terraform/local/delivery.tf`
- `infra/terraform/local/main.tf`

## 80424e4 Rank caller-private text and pgvector hits before limiting context and diversify document excerpts

- `apps/core-api/gemini_context.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214011000_private_context_search.sql`

## c4271fa Interpolate citation and approval settings, TLS authority and destination address in deployment overlays

- `compose.artifact-delivery.yaml`
- `compose.research.yaml`
- `infra/terraform/local/delivery.tf`
- `infra/terraform/local/research.tf`

## 911f558 Implement one-use snapshot-fenced ORCID public works pagination

- `apps/core-api/orcid_profile.py`
- `supabase/migrations/20261214012000_orcid_work_cursor.sql`

## 85dd5c6 Configure file-backed ORCID continuation signing

- `compose.orcid.yaml`
- `infra/terraform/local/research.tf`
- `infra/terraform/local/README.md`

## 1d39c7f Connect ORCID continuation to the Next.js BFF and Researcher selector

- `apps/web/src/app/api/ai/orcid/route.ts`
- `apps/web/src/lib/orcid.ts`
- `apps/web/src/server/ai/orcid.ts`
- `apps/web/src/components/app-shell/researcher.tsx`

## 85a8b67 Add paged ORCID works selectors to SwiftUI and Compose

- `native/apple/Sources/ResearcherWorks.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/ResearcherWorks.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`

## 9147199 Extend hosted adaptive delegation to a bounded third specialist

- `apps/core-api/gemini_objective.py`

## 0e43092 Harden delegated specialist scope and deduplicate assignments

- `apps/core-api/gemini_objective.py`

## 13dfb5f Persist hosted objective plan revisions behind an opt-in ledger

- `apps/core-api/gemini_objective.py`

## 4bc0dab Persist hosted objective plan revisions behind an opt-in ledger

- `apps/core-api/gemini_chat_api.py`

## 75137ea Persist hosted objective plan revisions behind an opt-in ledger

- `apps/core-api/gemini_chat_contracts.py`

## cb4f616 Persist hosted objective plan revisions behind an opt-in ledger

- `apps/core-api/offline_api.py`

## f5cd3bf Add durable hosted objective plan revision ledger

- `supabase/migrations/20261214013000_gemini_objective_plans.sql`

## 0570dbd Gate persisted hosted objective plans behind migration and operator flag

- `compose.research.yaml`

## 327f03c Gate persisted hosted objective plans behind migration and operator flag

- `infra/terraform/local/research.tf`

## 237c8cd Gate persisted hosted objective plans behind migration and operator flag

- `infra/terraform/local/README.md`

## e19a078 Fail closed on malformed objective dependency arrays

- `supabase/migrations/20261214013000_gemini_objective_plans.sql`

## daa5945 Bind plan revisions to the live durable root job

- `supabase/migrations/20261214013000_gemini_objective_plans.sql`

## 863e689 Isolate native ORCID stale-cursor handling

- `native/apple/Sources/NativeAPI.swift`

## 907d734 Isolate native ORCID stale-cursor handling

- `native/apple/Sources/ResearcherWorks.swift`

## d020b7a Bind durable local tool grants to fenced task and exact input

- `supabase/migrations/20261214014000_bound_local_tool_grants.sql`
- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/tool_registry.py`
- `services/tool-sandbox/src/main.rs`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/core-api/web_ai.py`

## 1f6d32c Expose fenced local grant revocation in native clients

- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`

## a30c54e Bind reviewed external effects to retained objectives and receiver receipts

- `supabase/migrations/20261214015000_objective_action_approvals.sql`
- `apps/core-api/artifact_dispatch.py`
- `apps/web/src/lib/library.ts`
- `apps/web/src/components/app-shell/artifact-delivery.tsx`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/core-api/web_library.py`
- `native/apple/Sources/DeliveryView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/DeliveryPanel.kt`
- `native/apple/Sources/Studios.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`

## 4c71ce7 Restore ORCID cursor source on current PR tree

- `apps/core-api/orcid_profile.py`
- `supabase/migrations/20261214012000_orcid_work_cursor.sql`

## 26ea709 Repair objective-bound external action approval and receipt migration

- `supabase/migrations/20261214015000_objective_action_approvals.sql`

## 1598475 Make one-use tool grant claim safe for parallel same-role tasks

- `supabase/migrations/20261214014000_bound_local_tool_grants.sql`

## b16be3e Bind hosted objective budgets, consent and retained lineage to durable jobs

- `supabase/migrations/20261214016000_hosted_plan_integrity.sql`
- `supabase/migrations/20261214017000_hosted_objective_lineage.sql`
- `apps/core-api/gemini_objective.py`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/lib/gemini-chat.ts`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/core-api/web_ai.py`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`

## c12228c Add independent hosted effect capacity and exact dispatch consent

- `supabase/migrations/20261214018000_hosted_effect_capacity.sql`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/lib/gemini-chat.ts`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`

## 2f3604e Require explicit consent for every hosted Gemini effect

- `supabase/migrations/20261214019000_gemini_consent_boundary.sql`

## b17d68e Remove legacy unconsented Gemini write RPCs

- `apps/core-api/offline_api.py`

## 412fd0d Add default-off hosted sibling admission

- `supabase/migrations/20261214020000_hosted_sibling_admission.sql`

## 73c40f1 Explicit local graphs and per-node grants

- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/tool_registry.py`
- `supabase/migrations/20261214021000_local_mixed_objective.sql`

## b7ea4d1 Web graph and durable receipt recovery

- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_worker.py`
- `supabase/migrations/20261214021000_local_mixed_objective.sql`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`

## cf216bc SwiftUI

- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`

## 9170781 Compose

- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`

## 2696b54 Python web

- `apps/core-api/web_ai.py`

## 500bff6 AAI-06 fixed external effects

- `apps/core-api/artifact_dispatch.py`
- `supabase/migrations/20261214022000_external_action_adapters.sql`

## d0774a5 AAI-06 fixed external effects

- `apps/core-api/web_library.py`
- `apps/web/src/lib/library.ts`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/artifact-delivery.tsx`

## ccf6416 AAI-06 fixed external effects

- `native/apple/Sources/DeliveryView.swift`
- `native/apple/Sources/Studios.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/DeliveryPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/StudioPanel.kt`

## 04e1e98 AAI-06 fixed external effects

- `apps/core-api/external_action_receiver.py`
- `compose.external-actions.yaml`
- `infra/terraform/local/delivery.tf`
- `docs/architecture/EXTERNAL_ACTION_RECEIVERS.md`

## 38e5bf4 Shared hosted token accounting

- `supabase/migrations/20261214023000_hosted_objective_token_budget.sql`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/offline_api.py`

## 0c82601 Hosted token budget clients

- `apps/web/src/lib/gemini-chat.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/core-api/web_ai.py`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`

This checkpoint also preserves individual-child admission when a sibling pair does not fit, Apple stop controls when budget-blocked, and identity-encoded delivery receipts.

## cb8d667 Mixed distributed specialists

- `apps/core-api/local_agent.py`
- `apps/core-api/local_run_worker.py`
- `supabase/migrations/20261214024000_mixed_distributed_specialists.sql`

## 572a70c Retained receipt recovery

- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_run_api.py`
- `apps/core-api/offline_api.py`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/app/api/ai/local/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `supabase/migrations/20261214025000_retained_local_recovery.sql`

## 2ff2dc8 Recovery client parity

- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/LocalSynthesis.swift`
- `native/apple/Sources/GeminiView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/LocalSynthesis.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `apps/core-api/web_ai.py`

## 3b10072 Repair prepared sibling migration

- `supabase/migrations/20261214020000_hosted_sibling_admission.sql`

## f9d1a53 Optional sibling admission headroom

- `supabase/migrations/20261214026000_hosted_sibling_headroom.sql`

## 8ed4138 Scheduled outcome conditions

- `supabase/migrations/20261214027000_scheduled_outcome_conditions.sql`
- `apps/core-api/workflow_schedule_api.py`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/components/app-shell/workflow-workspace.tsx`
- `apps/core-api/web_ai.py`
- `native/apple/Sources/Schedules.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/Schedules.kt`

## 7f7d14a Phase 16 private formats and offline PCM

- `services/model-training/speech.py`
- `apps/core-api/speech_worker.py`
- `apps/core-api/workflow_api.py`
- `apps/core-api/web_media.py`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/speech-jobs.tsx`
- `native/apple/Sources/MediaLibrary.swift`
- `native/apple/Sources/MediaDraft.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MediaDraft.kt`
- `infra/backup/media_snapshot.py`
- `supabase/migrations/20261214028000_private_media_formats.sql`

## 15a358a / 6a4bff8 Phase 17 shared hosted ceilings

- `apps/core-api/gemini_objective.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/public_web_assets/media-upload.js`
- `apps/core-api/web_media.py`
- `supabase/migrations/20261214029000_objective_aggregate_caps.sql`
- `apps/web/src/lib/gemini-chat.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/core-api/web_ai.py`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`

## 45b1043 / bd569a4 Registered local model and device identity

- `apps/core-api/local_registry.py`
- `apps/core-api/local_inference.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/specialist_worker.py`
- `apps/core-api/local_run_contracts.py`
- `apps/core-api/local_token_stream.py`
- `services/local-inference/entrypoint.sh`
- `services/model-training/serve.py`
- `compose.model-registry.yaml`
- `apps/web/src/lib/local-ai.ts`
- `apps/web/src/components/app-shell/local-workspace.tsx`
- `apps/core-api/web_ai.py`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ThinkFrameApp.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `supabase/migrations/20261214030000_bound_local_model_route.sql`
- `supabase/migrations/20261214031000_specialist_dispatch_fence.sql`

## c370ee4 / da8d9ff / c605cce Private background renders

- `services/tool-sandbox/src/render.rs`
- `services/tool-sandbox/src/main.rs`
- `apps/core-api/media_render_contracts.py`
- `apps/core-api/tool_registry.py`
- `apps/core-api/tool_api.py`
- `apps/core-api/workflow_runtime.py`
- `apps/core-api/workflow_worker.py`
- `apps/core-api/workflow_api.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_media.py`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`
- `apps/web/src/components/app-shell/media-render-panel.tsx`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `native/apple/Sources/MediaLibrary.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `supabase/migrations/20261214032000_private_media_renders.sql`
- `compose.workflows.yaml`
- `infra/terraform/local/main.tf`

## 846a398 / 9201899 Registered local claims and reviewed model selection

- `apps/core-api/local_registry.py`
- `apps/core-api/local_run_worker.py`
- `supabase/migrations/20261214030000_bound_local_model_route.sql`
- `supabase/migrations/20261214032000_private_media_renders.sql`
- `supabase/migrations/20261214033000_registered_local_claim.sql`
- `services/model-training/select_bundle.py`
- `services/model-training/README.md`

## 4696705 feat(routing): bind scoped capability previews and reviewed handoffs to fenced objective queues

- `apps/core-api/Dockerfile`
- `apps/core-api/gemini_chat_worker.py`
- `apps/core-api/grpc_bridge.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/offline_api.py`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261214034000_route_decisions.sql`

## b4422bd feat(clients): review objective routes, resource limits and exact evidence transfers across clients

- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/routes/route.ts`
- `apps/web/src/app/app/[module]/page.tsx`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/MainActivity.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/NativeAPI.swift`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/apple/Sources/ThinkFrameApp.swift`
- `native/desktop/index.html`

## daa1ca5 feat(media): fence private neural generation with pinned offline models and atomic artifact receipts

- `apps/core-api/Dockerfile`
- `apps/core-api/Dockerfile.public-web`
- `apps/core-api/durable_worker.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `apps/core-api/worker_observability.py`
- `apps/core-api/workflow_api.py`
- `apps/web/src/lib/execution-policy.ts`
- `compose.metrics.neural.yaml`
- `compose.neural-cuda.yaml`
- `compose.neural.yaml`
- `native/android/app/src/main/java/com/thinkframe/mobile/GovernanceControls.kt`
- `native/apple/Sources/GovernanceControls.swift`
- `services/model-training/Dockerfile.neural`
- `services/model-training/neural.py`
- `supabase/migrations/20261214035000_neural_media.sql`

## ec49f8c feat(media): manage approved generation jobs, private previews and exports across clients

- `apps/core-api/web_media.py`
- `apps/web/src/components/app-shell/media-editor.tsx`
- `apps/web/src/components/app-shell/neural-panel.tsx`
- `apps/web/src/lib/workflows.ts`
- `apps/web/src/server/ai/python-workflows.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/MediaDraft.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NeuralMedia.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/PrivateMedia.kt`
- `native/apple/Sources/MediaDraft.swift`
- `native/apple/Sources/MediaLibrary.swift`
- `native/apple/Sources/NeuralMedia.swift`

## df34066 feat(compute): place text and generation jobs using live scoped devices and lease-backed slots

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/local_api.py`
- `apps/core-api/local_run_worker.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `apps/core-api/offline_api.py`
- `services/model-training/neural.py`
- `supabase/migrations/20261214036000_compute_capacity.sql`

## 6de303a feat(gemini): require live credential-bound route evidence and recheck lineage at dispatch

- `apps/core-api/gemini_chat_worker.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214037000_route_readiness.sql`

## 911895f feat(infra): wire isolated neural workers into Terraform and the operator dashboard

- `apps/core-api/ops_dashboard.py`
- `infra/terraform/local/main.tf`
- `infra/terraform/local/neural.tf`
- `infra/terraform/local/variables.tf`

## 97d9870 feat(billing): add revisioned seat plans and non-collectible usage invoices with owner review

- `apps/core-api/Dockerfile`
- `apps/core-api/billing.py`
- `apps/core-api/grpc_bridge.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/usage.py`
- `compose.billing.yaml`
- `services/api-gateway/gateway.go`
- `supabase/migrations/20261214038000_workspace_billing.sql`

## 2190780 feat(admin): review seat terms and manage internal invoices on web and native clients

- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/billing/route.ts`
- `apps/web/src/components/app-shell/billing-panel.tsx`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/BillingPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/Administration.swift`
- `native/apple/Sources/BillingView.swift`
- `native/apple/Sources/NativeAPI.swift`

## 3bf3f1d feat(marketplace): track scoped installs and protect private edits during template upgrades

- `apps/core-api/library_api.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214039000_template_installations.sql`

## ec88c53 feat(web): search workspace templates and review tracked installation changes

- `apps/core-api/web_library.py`
- `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/installations.tsx`
- `apps/web/src/components/app-shell/project-library.tsx`

## 42d2448 feat(native): review template permissions and installation history on Apple and Android

- `native/android/app/src/main/java/com/thinkframe/mobile/Installations.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/Templates.kt`
- `native/apple/Sources/Installations.swift`
- `native/apple/Sources/Templates.swift`

## 8c73b09 feat(knowledge): isolate Office parsing and extract reviewed embedded images and mixed PDF text

- `apps/core-api/knowledge_api.py`
- `apps/core-api/knowledge_ingestion.py`
- `apps/core-api/public_web_assets/import-document.js`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/components/app-shell/knowledge-workspace.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/KnowledgePanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/KnowledgeView.swift`
- `native/apple/Sources/NativeAPI.swift`
- `packages/contracts/src/knowledge.ts`
- `services/pdf-preview/main.rs`

## 6cb16a2 Restore aggregate cap expressions and stage first replay without modifying historical SQL

- `scripts/stage_migrations.py`
- `supabase/migrations/20261214040000_hosted_budget_repair.sql`

## f6014d0 Bind reviewed model handoffs to a shared root with immutable token allocations and ancestry checks

- `apps/core-api/hybrid_routes.py`
- `supabase/migrations/20261214041000_shared_route_roots.sql`

## 343e95b Show shared allocations and chain reviewed evidence on web and native clients

- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/ObjectiveRouting.swift`

## 43f2c30 Repair the retained WAV and AIFF admission expression in the offline migration chain

- `scripts/stage_migrations.py`
- `supabase/migrations/20261214042000_private_formats_repair.sql`

## 1cdc38c Run scoped BLIP visual questions over private uploads and sampled MP4 frames in the offline worker

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `services/model-training/neural.py`
- `supabase/migrations/20261214043000_private_vision.sql`

## 0aa21ad Select private media versions and read or export visual evidence across clients

- `apps/core-api/offline_api.py`
- `apps/core-api/web_media.py`
- `apps/web/src/components/app-shell/neural-panel.tsx`
- `apps/web/src/lib/workflows.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/NeuralMedia.kt`
- `native/apple/Sources/NeuralMedia.swift`

## 9816a93 Stop linked route branches and reauthorize retained evidence at specialist dispatch

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/ObjectiveRouting.swift`
- `supabase/migrations/20261214044000_route_stop.sql`

## e7badf8 Bind optional Terraform GPU services and training resumes to approved physical devices

- `compose.neural-cuda.yaml`
- `infra/terraform/local/README.md`
- `infra/terraform/local/accelerators.tf`
- `infra/terraform/local/main.tf`
- `services/model-training/neural.py`
- `services/model-training/speech.py`
- `services/model-training/train.py`

## 1c708ec Account for retained CPU and CUDA lease intervals across worker fences in capacity reports

- `apps/core-api/usage.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/execution-budget.tsx`
- `apps/web/src/lib/execution-policy.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/apple/Sources/Administration.swift`
- `supabase/migrations/20261214045000_compute_occupancy.sql`

## 7f2fbae Release reviewed workflow occurrences through the existing time-bounded local and Gemini queues

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/ObjectiveRouting.swift`
- `supabase/migrations/20261214046000_scheduled_route_release.sql`

## e12a743 Add Rust-owned desktop Auth rotation, OS keyring opt-in and caller-scoped HTTPS requests

- `native/desktop/src-tauri/Cargo.toml`
- `native/desktop/src-tauri/src/main.rs`
- `native/desktop/src-tauri/src/session.rs`

## 80d98fb Connect native desktop workspace controls to reviewed routes, Chat, tools, private media and administration

- `native/desktop/index.html`
- `native/desktop/src/main.ts`
- `native/desktop/src/style.css`
- `native/desktop/src/workspace.ts`

## 3c3228a Manage schedules, sync decisions, enterprise policies and activity alerts from Tauri

- `native/desktop/index.html`
- `native/desktop/src-tauri/src/main.rs`
- `native/desktop/src-tauri/src/session.rs`
- `native/desktop/src/workspace.ts`

## dce16c1 Stream caller-bound desktop run snapshots and review exact hosted specialist requests

- `native/desktop/src-tauri/src/main.rs`
- `native/desktop/src-tauri/src/session.rs`
- `native/desktop/src/workspace.ts`

## ad9c38d Manage workspace membership and scoped role changes on desktop, Apple and Android clients

- `native/android/app/src/main/java/com/thinkframe/mobile/Administration.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/Administration.swift`
- `native/apple/Sources/NativeAPI.swift`
- `native/desktop/src-tauri/src/session.rs`
- `native/desktop/src/workspace.ts`

## a19c030 Preview exact Gemini thread transfers and fence reviewed turns against credential and source changes

- `apps/core-api/gemini_chat_api.py`
- `apps/core-api/gemini_chat_contracts.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214047000_reviewed_turns.sql`

## f4c0495 Review serialized chat excerpts and connection identity in both web clients

- `apps/core-api/web_ai.py`
- `apps/web/src/app/api/ai/gemini-chat/route.ts`
- `apps/web/src/components/app-shell/gemini-workspace.tsx`
- `apps/web/src/lib/gemini-chat.ts`

## 4d306cf Require a scoped chat turn preview before Apple and Android follow-ups

- `native/android/app/src/main/java/com/thinkframe/mobile/GeminiPanel.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`
- `native/apple/Sources/GeminiView.swift`
- `native/apple/Sources/NativeAPI.swift`

## f03baca Manage Gemini threads and compare independently released answers in Tauri

- `native/desktop/index.html`
- `native/desktop/src/workspace.ts`

## 948d8c5 Disambiguate retained Gemini rows at bounded queue admission

- `supabase/migrations/20261214048000_gemini_queue_scope.sql`

## d273645 Bind registered local route review and lease admission to loaded context limits

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/local_inference.py`
- `apps/core-api/local_run_worker.py`
- `services/model-training/serve.py`
- `supabase/migrations/20261214049000_loaded_model_context.sql`

## f379bb6 Join released sibling branches locally with transitive source and revision guards

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/offline_api.py`
- `supabase/migrations/20261214050000_route_fan_in.sql`

## cac3d71 Offer local sibling synthesis and explicit excerpt review on all route choosers

- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/desktop/src/workspace.ts`

## 0320f6e Apply loaded model limits to streaming usage and disable implicit GGUF context shifts

- `apps/core-api/local_token_stream.py`
- `services/local-inference/entrypoint.sh`

## 5449a96 Stage digest-reviewed GGUF and Transformers registration, scope reduction and retirement

- `apps/core-api/local_registry.py`
- `compose.model-registry.yaml`
- `services/model-training/Dockerfile.promotion`
- `services/model-training/change_registry.py`
- `services/model-training/select_bundle.py`

## 473eb3b Process private images, audio and clips offline and support reviewed image-to-image diffusion

- `apps/core-api/hybrid_routes.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `services/model-training/Dockerfile.neural`
- `services/model-training/media_codec.py`
- `services/model-training/neural.py`
- `supabase/migrations/20261214051000_private_media_transforms.sql`

## c896eef Select compatible private media and offline operations in web and native clients

- `apps/core-api/web_media.py`
- `apps/web/src/components/app-shell/neural-panel.tsx`
- `apps/web/src/lib/workflows.ts`
- `native/android/app/src/main/java/com/thinkframe/mobile/NeuralMedia.kt`
- `native/apple/Sources/NeuralMedia.swift`
- `native/desktop/src/workspace.ts`

## 634a518 Bind input digests to private media receipts and search retained visual answers without a shadow index

- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/web_media.py`
- `apps/web/src/components/app-shell/neural-panel.tsx`
- `apps/web/src/lib/workflows.ts`
- `native/desktop/src/workspace.ts`
- `supabase/migrations/20261214052000_media_provenance.sql`

## d1f0d19 Expose reviewed input provenance, media search and local playback in native workspaces

- `apps/core-api/neural_media.py`
- `native/android/app/src/main/java/com/thinkframe/mobile/NeuralMedia.kt`
- `native/apple/Sources/NeuralMedia.swift`
- `native/desktop/src/workspace.ts`

## Operator alert severity and bounded local notification integration

- apps/core-api/ops_dashboard.py — severity-bearing queue, lease, specialist, Gemini ambiguity and exporter alerts; explicit operator actions; deduplicated lifecycle transitions; bounded 64-event history; five-minute per-alert local journal cooldown with immediate clear notifications; authenticated severity/action API projection; reserved-versus-occupied resource labels.
- supabase/migrations/20261214053000_worker_pressure.sql — existing aggregate pressure contract consumed by the dashboard; no migration change in this increment.
- Runtime provider credential/quota readiness and physical utilization are deliberately not inferred where the source contract does not provide those measurements.

## Tauri inline playback of verified private video results

- `native/desktop/src/workspace.ts` — renders verified MP4 receipts with an inline controls-enabled video player using a temporary object URL; revokes media resources when the result panel closes or is removed.

## Media implementation refinements after the composite route commit

- The optional caption payload is nested under the exact source-bound video input envelope; the worker publishes the separate caption digest through the existing fenced receipt boundary.
- The neural worker health wire contract remains backward compatible; the generator only advertises video-understanding when the pinned CPU speech socket identity matches, and rechecks that identity before transcription.
- The offline neural registry explicitly accepts the video-understanding family. The output includes a bounded sampled visual evidence summary; it is not full temporal reasoning.
- Offline decoding uses the pinned `imageio-ffmpeg==0.5.1` package. Subtitle cue intervals are clipped to the supported twenty-second window.

## Loaded-runtime context enforcement

- `apps/core-api/local_inference.py` — typed runtime profile, authenticated capacity discovery, exact template input reservation and pinned calls.
- `apps/core-api/local_token_stream.py` — same profile and reservation, authorization after waiting for capacity, pinned adaptive synthesis.
- `services/model-training/serve.py` — loaded context metadata and non-generating input count endpoint.
- `apps/core-api/local_agent.py` — model context-aware planning and evidence budgeting without trimming the original objective.

## Registered loaded-context binding · 2026-12-14

Source commits `70f394e65e859d59349e7ad1b50cdfd28a8c04db` and `419816f078cddd2efcd8638647b165eef3cbadac`. AAI-03/04/05/07/08/09. Runtime profiles and exact input reservations extend the existing 49000 registry. Forward migration 20261214055000_context_profile_binding.sql is prepared. Updated local_run_worker.py, specialist_worker.py, hybrid_routes.py and all five route previews, including Next.js, Python web, desktop, SwiftUI and Compose. No validation or activation performed. The original remote head did not contain migration 54000 or the documented composite-media code; the missing media source is not complete. Existing 4,096 platform ceiling remains.

## Private media restoration and timed captions · 2026-12-14

Source commits `6f26e1b3fd13d24f61368e4868a1fc3295f06b19` and `d18e09275fa6303865586cc6bf1e28f1e622662b` supersede the earlier missing-media checkpoint. The existing 54000 migration name is now present on the remote integration branch; 56000 extends its source-bound ledger with SRT/VTT artifacts. Approved workspace-bound BLIP plus CPU speech routes combine bounded sampled-frame evidence, local transcription and optional private subtitle sidecars. Independent source versions and digests fence publication. Supported private media now includes FLAC, Ogg, M4A and Matroska, in addition to the earlier formats. Fixed offline audio presets add denoise, speech filtering, leading-silence removal and a three-second clip. The existing imageio-ffmpeg 0.6.0 pin is retained for the neural image and added to speech inference; no unapproved models were downloaded. Caption-only routes use a registered CPU recognizer's emitted CTC word offsets and actual convolutional stride, group bounded monotonic cues, and fail closed when offsets are unavailable. These are decoded-audio-relative timings, not verified dialogue or a guarantee of alignment to every container's video timeline. The five clients can select caption sidecars and preview/export receipt-verified SRT/VTT artifacts; source and output remain private with the existing expiry and erasure controls. Phases 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 remain In Progress. No runtime validation, tests, CI inspection, hosted migration, deployment or activation performed. Next: automatic reviewed mixed-model graph scheduling; full timeline/long-file media processing and hardware/runtime acceptance remain open.

## Reviewed mixed-model objective graph · 2026-12-14

Source commit `0ce19ac7ccac26993da8a8f160b45282b7a9b45f` and prepared migration `20261214057000_reviewed_route_graph.sql` extend the existing route roots and legs. A reviewed local planner run produces a strictly validated JSON plan of one to three independent text specialists and one local final synthesis. The exact retained planner-release digest binds the plan. Each branch uses the existing credential, model, context, quota, output, shared-budget, lease and consent checks; the graph grants no authority, reserves nothing when read/bound, cannot add unreviewed branches, and never sends unrelated plan text to Gemini. Atomic per-node admission allows each node once and requires current released dependencies; local fan-in waits for all branch releases and retains transitive source authorization. Next.js, Python web, Tauri, SwiftUI and Compose can draft/review/bind the plan, refresh its durable node state and preview/approve a ready node. Local-only plans reject Gemini assignments. Failure/expiry/erasure leaves the affected graph unavailable or blocked; no automatic uncertain replay or automatic provider transfer. The current graph shape is deliberately bounded fan-out/fan-in, not arbitrary mixed DAGs, automatic dispatch without approval, general tool/media-node graphs or adaptive replanning of failed branches. AAI-03/04/05/07/08/09 and Phases 10/13/17/20 remain in progress. Runtime, model output compatibility, migration replay and client acceptance remain unverified under implementation-only scope.

### Provider readiness, measured hardware and temporal evidence (2026-12-14)

Implementation-only source increments: `6a9f72c01067cd7b6eb9f17bae3978e41f8a7aef` adds forward migration `20261214058000_provider_readiness_metrics.sql` and extends Gemini worker/pressure observations and the private operations dashboard with current credential and worker binding, independent account/free-model/billing/health evidence, and provider/model/user/workspace request and token window headroom. Absent, stale or incomplete evidence is unavailable; metrics do not authorize or dispatch inference. `18df720869accdfab83825b10b942e51bcf409b2` adds the optional authenticated loopback host exporter (8067) for measured CPU activity, memory and visible NVIDIA device utilization/VRAM, with no tenant or device UUID labels. The systemd service requires operator-configured credentials, host driver access and explicit activation; select `hardware` in the operations dashboard worker list. Measured values are distinct from allocation reservations.

`473212705b4ebd15a573fbdf716b774a1cfb22dd` adds decoder-observed frame presentation timestamps and bounded ordered visual samples, optional real tokenizer language metadata, and audio PTS association only when the resampled PCM clock and contiguous decoded sample count are verified. Subtitle sidecar alignment remains explicitly unverified; repeated sampled answers are not continuous scene recognition. Existing source, output, speech deployment and processor digests, 4 MiB input/20-second audio limits, private receipts and cancellation boundaries remain. Re-registration of the changed approved codec artifact is required for activation; no model or service was activated. Caption revision editing, broader mixed graph scheduling/recovery, complete compute/governance accounting and other outstanding phase source work remain open. No validation, migration replay, CI inspection, deployment or hosted calls were performed.

## Exact loaded-tokenizer route preview · 2026-12-14

Source commits `741dc86f14f7c2209048e508d930540b8af69130` and `4992ed1444c3acd7e4e8dc3c646ceba4904e90b4`.

Registered route preview now uses the authenticated non-generative `/v1/chat/completions/input_tokens` endpoint with the exact reviewed user-message shape. It rechecks the exact active route and complete loaded `ContextProfile` before and after tokenization. Missing counts block eligibility; no UTF-8 byte estimate fallback is used. The exact count participates in the route decision digest and effective-context/output comparison. Existing migrations 49000 and 55000 remain authoritative; no migration was added. Existing clients already display context state and input/output/remaining capacity.

This closes route-preview byte estimation only. Later planner, knowledge, tool and specialist prompt compositions still require exact dispatch-time accounting. Broader adaptive graph expansion and cross-engine recovery remain open. No tests, builds, lint, type checks, manual CI inspection or validation were run.


## Exact local prompt accounting · 2026-12-14

Implementation commit `3645cd2d67e98cf1240ae602bab687e23d13a91f` adds exact local prompt measurement at the final serialized-message boundary. The loaded llama.cpp or Transformers listener's non-generative input-token endpoint measures the complete system/user message array using the same configured chat template as generation. The measurement includes a digest of the exact serialized completion payload, registered route, artifact/inventory revision, device identity and full loaded context profile. Dispatch repeats the count and rejects any changed payload, route or profile before generation. Planner, each model specialist, direct answer and final synthesis receive independent measurements; streamed synthesis is checked against the same measurement. Knowledge selection now measures the full composed prompt for each candidate excerpt and retains only excerpts that fit the actual loaded context; it does not use byte estimates as token counts. The route preview digest includes its exact input bound and explicitly labels that preview as objective-only, not a guarantee for later planner/evidence prompts.

Forward migration `20261214060000_local_prompt_token_reservations.sql` adds private, RLS-protected, immutable per-node input/output reservations over the existing local objective and route-root ledgers. Reservation admission is transactional, bound to actor/workspace, objective/root, worker/fence, route and context profile, and rejects changed retries. Reservations are conservative across interrupted attempts; no ambiguous generation is replayed or refunded. Existing 5,120 local-output route-tree ceiling remains authoritative; the additional local prompt ledger separately caps aggregate input and output. The migration is prepared only and has not been applied.

Changed source: `apps/core-api/local_inference.py`, `local_agent.py`, `local_run_worker.py`, `local_token_stream.py`, `local_api.py`, `hybrid_routes.py`, and the new migration. This is an implementation increment, not proof of runtime acceptance. The local durable reservation path is currently bound to registered local deployments; legacy unregistered paths still receive exact per-call tokenizer/context checks but do not receive the new durable per-objective reservation ledger. Distributed specialist replies are checked against the coordinator's measured prompt count, while a separate specialist-side durable reservation and exact digest handoff remain follow-up work. Tool nodes are non-model operations and do not reserve model tokens. Gemini retains its existing model-derived input upper-bound and quota reservation contract; exact provider tokenization of the final hosted wire payload is not claimed. All route previews remain non-executing. No tests, builds, formatting, lint, type checks, CI inspection, database replay, hosted migration, deployment or activation were performed. AAI-03/04/05/07/08/09 and Phases 08/10/12/13/17/20 remain in progress.

Continuation: extend the durable reservation contract to remote specialist workers and mixed-graph local node dispatch; then continue caption revisions, longer bounded media, adaptive mixed-engine recovery, accelerator accounting, enterprise lifecycle, integrations and remaining native parity.


## Gemini provider token counting increment · 2026-12-14

Source commits `c77f068baa737a6a09e86983d79038ebee2e73db`, `dab2921b0ecd3c5a6f81ae20f6859a80ead30168`, `4f5dcb706d6763a148d0d44e137372540b0317b3`, `a9c453acf047e57e0c5176d0940e6e29da5b3177` and `46cd00d4c8531b2ecda0a186f8ae319fa61a73e5` add a Gemini `models.countTokens` preflight for the exact final text-only GenerateContent body. The count request uses the selected model resource and wraps the same contents/systemInstruction/generationConfig request as `generateContentRequest`. The result is bound to a SHA-256 digest of the canonical final GenerateContent body and model identity, is exposed only as accounting evidence, and does not grant inference authorization. A count above the pre-reserved provider upper bound blocks dispatch. Authentication and rate-limit errors fail closed; unsupported request types, unavailable count endpoint and malformed responses retain the existing conservative provider upper-bound reservation and represent exact count as unavailable. The rehearsal transport now receives the same prepared request body that was counted, avoiding a second divergent serialization.

The currently supported exact-count shape is the existing text-only Gemini request generated by `prepare_text`. Image/audio/video and arbitrary tool/function-declaration request shapes are not represented by this adapter and remain conservatively bounded/unavailable; generationConfig fields not counted by the provider are not claimed to be exact prompt tokens. The live claimed-Gemini runtime also runs countTokens immediately before its stream dispatch and reauthorizes after counting. CountTokens is not an execution grant. Existing strict-free eligibility, quota reservation, credential claim, shared-budget, usage receipt and uncertainty rules remain authoritative. No new provider or paid fallback was added. No tests, builds, lint, formatting, type checks, CI inspection, DB replay, hosted migration, deployment or activation were performed. Runtime acceptance and provider behavior remain unverified.

Next dependency-ready source unit: propagate provider count evidence and exact request digest into the existing durable Gemini quota/reservation and objective receipt records, then complete coordinator-side local prompt settlement and arbitrary mixed-graph local-node lifecycle. Preserve conservative reservation for every unsupported Gemini request shape.


Migration inventory addition: `20261214062000_gemini_token_count_evidence.sql` — immutable provider count evidence and actual-usage reconciliation attached to the existing Gemini quota reservation row; prepared only, not applied.


## Durable Gemini count evidence and coordinator local settlement · 2026-12-14

Source commits include `f6f240255f7ab8d69f0d163cfb3d912a0b3c7bf4`, `efe7fb0ffd7249adfc5e8386a80361aa1cfc194a`, `36959392e54ce293352375ba03e55f3c9ca2656c`, `8603cc11816545863bbac84ec01e3ebb55737ac4`, `1f48351de323fcd4f9f24dc88175ab271da0b103`, `a2caec4e10d11a3b57c2d4d0316c9a9488f979f3`, `77836d66e0dca57dae80f94db098161d9c242d54`, `f4f0485b891e03ec30badddebc3d201d6a23d714`, `eb213d5c3a86105d05b4d9d3af6dd076688cf233`, `c8ebf32084ff235de4648b5b75d890a5b27a0477` and `41ce0a9cd98ad62ddfc9e7d89dd1566ca216f8eb`. Forward migration `20261214062000_gemini_token_count_evidence.sql` adds immutable count-preflight evidence directly to the existing `public.ai_free_quota_reservations` rows; it does not create a second provider ledger. The service-only RPC binds evidence to the claimed quota reservation, durable worker/fence, actor, workspace, root, node, model, credential revision, model evidence revision and route digest. It stores request digest, count-response digest, method, timestamp, modality, coverage and exact count or an explicit unavailable status. Count evidence is persisted before the durable effect barrier and cannot authorize inference or settle a provider charge. The existing quota lifecycle continues to hold the provider request, actual usage and independent cost reconciliation. A forward wrapper records whether exact preflight input count matches provider-reported actual input usage; mismatches are explicitly surfaced while conservative settlement rules remain in force. The live Gemini worker now requires the evidence callback and moves the effect barrier after count preflight, preventing a count-only request from being recorded as inference dispatch.

The supported exact count remains the current text-only `prepare_text` GenerateContent request. Unsupported/failed count operations persist `unavailable` evidence and retain the model-derived conservative upper bound. Image, audio, video and arbitrary function-declaration payloads are not claimed to be exactly counted by this adapter. Provider-reported usage, count evidence and independently verified zero-cost evidence remain separate. No paid fallback or alternate provider was added.

The registered-local coordinator now invokes the existing SQL `dispatch_local_prompt_tokens`, `settle_local_prompt_tokens` and `mark_local_prompt_uncertain` lifecycle for non-distributed local model calls. Distributed specialist nodes continue using the same reservation and specialist preflight/dispatch/settlement row, avoiding double reservation. Coordinator recovery reads the existing `read_local_prompt_budget` projection before execution and reconciles again after completion, so retained reservations are not double-counted on resume and uncertain dispatched work remains charged. Local root totals are checked against actual successful usage without refunding unresolved reservations. Tool-only nodes remain outside model-token accounting.

Prepared migration only; no database replay or hosted migration was applied. No tests, builds, formatting, lint, type checks, browser checks, manual CI inspection, deployment or activation were performed. Runtime acceptance, provider API behavior, and external zero-cost evidence remain unverified. The reviewed objective graph is still bounded fan-out/fan-in, not arbitrary adaptive mixed DAG scheduling. Next source work is dependency-ready adaptive graph scheduling/recovery and the remaining Phase 16 media lifecycle, accelerator accounting, enterprise, connector/marketplace, native parity and infrastructure gaps. Phases 04–21, AAI-01–09 and the technology checklist remain in progress where source requirements are still open.


Migration inventory addition: `20261214063000_adaptive_route_dependencies.sql` — bounded topological local/Gemini route dependencies and dependency-aware readiness in the existing reviewed graph; prepared only.


## Reviewed mixed-graph dependency scheduling · 2026-12-14

Prepared forward migration `20261214063000_adaptive_route_dependencies.sql` extends the existing `private.reviewable_graph` validator and `public.review_route_graph` projection without adding another queue or ledger. Reviewed graph plans can now express up to three bounded local/Gemini model nodes in topological order, with each non-final node having either no predecessor or one previously declared predecessor; the existing final local synthesis remains the bounded fan-in over all released nodes. A dependent node is not marked ready until its predecessor has a released, authorized source receipt. The returned node projection identifies the dependency and source job. Existing per-node consent, payload digest, model/route eligibility, quota, root-budget, worker lease and dispatch gates remain in the original route submission path. Parallel independent nodes remain possible under the existing single-flight/route capacity controls. The graph is still deliberately bounded: it does not yet support arbitrary multi-parent intermediate joins, conditional nodes, general Rust tool/knowledge/media nodes, automatic permission expansion or full adaptive reassignment after uncertain effects. Migration is prepared only; runtime acceptance and migration replay remain pending.


Graph refinement: migration `20261214063000_adaptive_route_dependencies.sql` now validates a topologically ordered bounded DAG in which each non-final node is independent or depends on one earlier node, and final synthesis depends on the graph's terminal nodes. This permits mixed sequential chains and independent branches while preserving exact released-source receipts. `route_siblings` resolves the actual terminal dependencies for fan-in rather than assuming all terminals share one parent. Intermediate multi-parent joins, conditional/tool/knowledge/media nodes and automatic uncertain-effect reassignment remain unsupported and must stay blocked rather than being silently dropped.


## Adaptive graph operation and five-client media review · 2026-12-15

Latest source continuation follows the remote graph-operation implementation and PR #92 migration reconciliation. The exact 66000 evidence and target-specific staging map are documented in `MIGRATION_66000_RECONCILIATION.md`.

### Capability-gate and workflow-worker source

Commits:
- `5e597c87dc8a25941b37c135dc1f304352a4e1f1`
- `4dd9a5737e82db2e57066287a6313e2e83c298b3`
- `161a5b489819e4f0ccf55f09b2cda976c80bb317`
- `0be5f5c060b3b41a7bad4c5ffa2704c0ccec9af7`

Files:
- `apps/core-api/graph_routing.py`
- `apps/core-api/workflow_worker.py`
- `apps/core-api/workflow_runtime.py`

The workflow worker is no longer disabled solely because Rust tools are disabled. Knowledge graph nodes continue through the existing fenced retrieval RPC. Pure tool nodes fail closed when the Rust tool runtime is disabled, without consuming retry attempts.

### Cross-client exact media operation review

Next.js commits: `437f264ad5c9349dd8316ca802b541cb98961818`, `39f5993de6696d52d1f960506721d7a57847cda2`, `f1888d80f0ca9c082696fd9e2a6e4db70fa9e870`.

Tauri commit: `d2aa472f736a6ed4c737ff6b2e90dac9a2dff9bf`.

SwiftUI commits: `45045514dc68437748d8bf58097f09ee4d604f44`, `ab04c03717f876e956976dada8948867247aea96`.

Jetpack Compose commits: `9a20e1add9ed96581dcab8d4161345b1c0dab095`, `8421952e954245bd9a323abae6d56448f35662a9`, `f4ecdfbb611c06adadbc2d008aef57bc70b1a172`.

Python-rendered web commits: `6ae7493d3c127ed27d83ab5ac28515254b282d52`, `15ba842eed472b3e3f712529f2a26561ccbd6712`, `2ff141298d0b2e63c9cbe6cb112a9701886c89b7`.

Files:
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/desktop/src/workspace.ts`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `apps/core-api/web_ai.py`

Each client now selects a currently registered media deployment, an eligible private source where required, and an optional caption sidecar; re-previews using the same request ID; and requires explicit approval for the exact media route and source versions. Graph node projections display condition and dependency states. The Python web view renders up to the server-enforced fifteen-node ceiling.

### Documentation

- `docs/migration/GRAPH_OPERATION_CONTINUATION.md`
- `docs/migration/MIGRATION_66000_RECONCILIATION.md`
- `docs/migration/INTEGRATION_IMPLEMENTATION.md`

No new database migration was added in this increment. Existing migrations `20261214064000` through `20261214066000` and `20261215000200`–`20261215000300` are preserved. Runtime acceptance, builds, tests, migration replay, manual CI inspection, deployment and activation were not performed.


## Graph node and specialist-branch cancellation · 2026-12-15

Backend:
- `apps/core-api/hybrid_routes.py`
- Uses existing `public.cancel_durable_job(uuid,uuid)` RPC; no new queue, migration or cancellation ledger.
- Exact root, graph revision, node and actor/workspace are checked before cancellation.
- Branch descendants are traversed and cancellation is requested in reverse topological order.
- Final `finish` synthesis is preserved for specialist-branch cancellation unless `finish` itself is selected, allowing released partial evidence to remain usable.
- Running jobs remain cancellation-requested until their worker settles; the existing effect barrier/reconciliation policy remains authoritative.

Client integration:
- Next.js: `apps/web/src/components/app-shell/route-chooser.tsx` — explicit node/branch confirmation, cancellation receipts and graph refresh.
- Python-rendered web: `apps/core-api/web_ai.py` — confirmation forms, receipts and graph refresh.
- Tauri: `native/desktop/src/workspace.ts` — native confirmation and refreshed graph.
- SwiftUI: `native/apple/Sources/ObjectiveRouting.swift` — confirmation dialog and cancellation receipts.
- Jetpack Compose: `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt` — AlertDialog confirmation and receipts.

Commits: `c77d9936772f1cbd0fcd17e44289d58b4dc10a15`, `cf07ae3de3122f67e7a2dd0879946b9da41d9b24`, `e27c02efa81b8b8aea00a039db1041162dc971ee`, `0bbec41649d4794030307dfda99ab7de97f64a3f`, `47504170e0b6e4a2395807860099b885ab85e7a7`, `1327c50c2f803be6aac512d94d57f4d3a7c0738e`, `3ef558a4ea6b3efa504e0e638103d6addafe045e`, `bf46c4979569f39fcdf70a953506d711e247765d`, `85346cd58f45cc763ceeda225a8535e1c41e069c`, `f09ed119f2b44619efe44bbd2ea22fb337ba09fb`, `1ee1c18848bccd9c9a208d405ce6e8d3c56c6eaf`, `749a0891f6b171a73a0ee1e6f3679625bf291abe`, `ffd4914c4b7cb7d13308cd161ba9c7052d727a2a`, `a4cb2eea628eac2d7817ba78297a8648cd6db5cf`, `1f1e328f441cadfaf441d45db53374859e07e982`, `d208434994fe34735aa3a5c907059e95f187a9b7`, `c8f17894bb5ad0c99f617bda0e6045d018c3338b`, `ebbc4458abec207cfe591d1b2a33d326c975512c`, `17925821b3acaf628569258d93d43389cb646c2d`.

No migration was added. Runtime acceptance, builds, tests, browser/database validation, migration replay and manual CI inspection remain unperformed.


## Retained graph authorization clients · 2026-12-15

Source implementation continues from confirmed PR #90 head `611196c0732a79f7cd5a8dbc2c1abf015b3cd4e4`; that commit's Next.js controls, exact manual decision binding and Redis worker wakeup are preserved. Python compatibility forms, the Rust-owned Tauri API bridge, SwiftUI and Jetpack Compose now expose explicit per-node fixed-input pure-tool/knowledge authorization and revocation. Requests retain caller, workspace, root, node, exact graph digest and explicit consent. The API checks node-specific RPC receipts and returns a freshly read graph. Clients display server authorization/execution states and reject stale workspace/session responses. Manual tool/media approval keeps the original reviewed payload and operation decision.

Applicable scope: AAI-06/08/09, Phases 11/13/20; S5-02/S5-05 and S7-01/S7-02/S7-03/S7-04. Next.js remains the only product web frontend; Python-rendered forms remain an explicitly selected compatibility surface. The existing SQL authorization functions and durable controller are reused. No migration is added by this client unit.

Source behavior and remaining boundaries are recorded in [graph continuation](GRAPH_OPERATION_CONTINUATION.md). Automatic operation-specific media/local/Gemini advancement, cancellation of unadmitted authorized descendants, fair bounded controller scans, immutable adaptive revisions, resource accounting and broader phase/stack work remain incomplete. No phase or sprint is marked complete. Runtime acceptance, external activation and production deployment remain separate pending activities. No tests, validation builds, lint, formatting checks, type checks, browser/database validation, migration replay or manual CI inspection/triggering were performed.

Changed source:

- `apps/core-api/graph_routing.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/web_ai.py`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/desktop/src/workspace.ts`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`

Next exact implementation unit: root-bound cancellation that closes unadmitted grants and fair controller polling; then independently typed media grants with source-byte integrity, registered runtime constraints and existing-worker admission. Preserve all historical SQL including both 66000 files, reserved staging version15000100 and migrations15000200–15000400.


## Atomic graph cancellation and fair continuation · 2026-12-15

Source checkpoint: retained-client controls confirmed at `158cd67c422783c53103439e66d70afa788f45fc` (same tree as local `92557caaf77dfd0c3390e2decdfadd7b9fcfc22b`). Prepared `20261215000500_graph_control_lifecycle.sql` adds atomic cancellation of admitted and unadmitted nodes, append-only cancellation identity, cancellation-aware grants/dispatch, fair bounded controller polling, actual workflow resource blockers and private budget projection. All retained clients expose unadmitted cancellation; revocation is operation-neutral. The existing queue, workers and authorization RPCs remain authoritative.

See [the current implementation checkpoint](INTEGRATION_IMPLEMENTATION.md) for exact files, boundaries and delivery details. Source implementation of this unit is complete; runtime acceptance remains pending. No tests, builds, lint, type/format checks, browser/database validation, migration replay or manual CI operations were run. Broader phases, AAI requirements and technology sprints remain incomplete. Continue with typed media/model grants and existing-worker automatic advancement; no historical SQL or staging identity was rewritten.

## Exact operation grants, caption edits, revisions and resource evidence · 2026-12-15

Preceding confirmed delivery: remote `05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da`, same tree as local checkpoint `1f1047a6658bf8789cfc0b8c91ecd4b017503b88`. This source increment retains the same PR/branch and all historical migrations. See [the exact behavior/dependency record](GRAPH_AUTHORIZATION_AND_RESOURCES.md) for source limits and acceptance status.

### Core and workers

- `apps/core-api/graph_media_authorization.py`, `graph_model_contracts.py`, `graph_adaptation.py`, `graph_routing.py`, `hybrid_routes.py`, `offline_api.py`
- `apps/core-api/neural_media.py`, `neural_worker.py`, `private_media.py`, `caption_revisions.py`, `web_media.py`
- `apps/core-api/local_agent.py`, `local_run_worker.py`, `specialist_worker.py`
- `apps/core-api/gemini_objective.py`, `gemini_runtime.py`, `provider_runtime.py`, `gemini_chat_worker.py`, `gemini_live_worker.py`
- `apps/core-api/root_resources.py`, `operation_resources.py`, `durable_worker.py`, `workflow_api.py`, `workflow_runtime.py`, `workflow_worker.py`, `web_ai.py`, `Dockerfile`
- `services/model-training/neural.py`

### Retained applications

- `apps/web/src/components/app-shell/route-chooser.tsx`, `neural-panel.tsx`, `caption-panel.tsx`, `root-resource-panel.tsx`, `graph-adaptation-panel.tsx`
- `apps/web/src/lib/workflows.ts`, `apps/web/src/server/ai/python-workflows.ts`, `apps/web/src/app/api/ai/media-file/route.ts`
- `native/desktop/src/workspace.ts`
- `native/apple/Sources/ObjectiveRouting.swift`, `NeuralMedia.swift`, `CaptionRevisions.swift`, `RootResources.swift`, `GraphAdaptation.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`, `NeuralMedia.kt`, `CaptionRevisions.kt`, `RootResources.kt`, `GraphAdaptation.kt`

### SQL and offline preparation

- `supabase/migrations/20261215000600_graph_media_authorization.sql`
- `supabase/migrations/20261215000700_gemini_count_contract_repair.sql`
- `supabase/migrations/20261215000800_specialist_prompt_reauthorization.sql`
- `supabase/migrations/20261215000900_graph_model_authorization.sql`
- `supabase/migrations/20261215001000_caption_revisions.sql`
- `supabase/migrations/20261215001100_adaptive_graph_revisions.sql`
- `supabase/migrations/20261215001200_root_resource_attribution.sql`
- `scripts/stage_migrations.py`

The roadmap pair, prompt/follow-up and technology checklist, integration/graph continuation, migration inventory/reconciliation and applicable autonomous/compute architecture records are synchronized. No source in the existing test or CI safeguards was changed; runtime acceptance and deployment remain pending.

Transport source in this unit also includes `apps/core-api/python_web.py`, `apps/web/src/app/api/ai/routes/route.ts` and `native/desktop/src-tauri/src/session.rs`; only exact graph review receives the larger bounded deadline. Native revision proposal/acceptance controls are implemented across all retained clients.

## Workspace entitlement definitions, enforcement and native controls · 2026-12-15

- `supabase/migrations/20261215001300_workspace_entitlements.sql`
- `apps/core-api/workspace_entitlements.py`, `billing.py`, `offline_api.py`, `graph_routing.py`, `web_entitlements.py`, `web_ai.py`, `Dockerfile`, `Dockerfile.public-web`
- `apps/core-api/caption_revisions.py` (lazy core RPC import for the public compatibility receipt model)
- `apps/core-api/tool_api.py`, `local_api.py`, `local_token_stream.py`, `knowledge_api.py` (membership-bound synchronous execution restrictions; managed local inference requires its durable reservation path)
- `apps/core-api/grpc_bridge.py`, `services/api-gateway/gateway.go` (fixed entitlement route and bounded exact graph-review transport)
- `.env.example`, `compose.billing.yaml`
- `apps/web/src/lib/entitlements.ts`, `apps/web/src/app/api/ai/entitlements/route.ts`, `apps/web/src/components/app-shell/entitlements-panel.tsx`, `billing-panel.tsx`
- `native/desktop/src/workspace-entitlements.ts`, `native/desktop/src/workspace.ts`, `native/desktop/src-tauri/src/session.rs`
- `native/apple/Sources/WorkspaceEntitlements.swift`, `BillingView.swift`, `NativeAPI.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/WorkspaceEntitlements.kt`, `BillingPanel.kt`, `NativeApi.kt`

Contracts, resource units, default-off write gates and remaining source scope are in [WORKSPACE_ENTITLEMENTS.md](WORKSPACE_ENTITLEMENTS.md). No test/CI safeguards were changed or disabled, and no runtime acceptance operation was performed.


## Bounded audio checkpoint continuation · 2026-12-15

- `supabase/migrations/20261215001400_longform_media_chunks.sql`
- `apps/core-api/longform_pcm.py`, `longform_media.py`, `longform_worker.py`
- `apps/core-api/graph_media_authorization.py`, `graph_routing.py`, `hybrid_routes.py`, `neural_media.py`, `neural_worker.py`, `workflow_api.py`, `offline_api.py`, `caption_revisions.py`, `web_media.py`, both core/compatibility Dockerfiles
- `apps/web/src/lib/longform-media.ts`, `workflows.ts`, `apps/web/src/server/ai/python-workflows.ts`
- `apps/web/src/components/app-shell/longform-media-panel.tsx`, `neural-panel.tsx`
- `native/desktop/src/longform-media.ts`, `workspace.ts`
- `native/apple/Sources/LongformMedia.swift`, `NeuralMedia.swift`, `CaptionRevisions.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/LongformMedia.kt`, `NeuralMedia.kt`, `CaptionRevisions.kt`

Exact source and acceptance boundaries: [LONGFORM_MEDIA_CONTINUATION.md](LONGFORM_MEDIA_CONTINUATION.md). No tests or CI safeguards were changed.


## Private graph monitoring source · 2026-12-15

- `supabase/migrations/20261215001500_private_graph_observability.sql`
- `apps/core-api/graph_observability.py`, `worker_observability.py`, `workflow_worker.py`, `durable_worker.py`, `ops_dashboard.py`, `Dockerfile`
- `docs/operations/GRAPH_OBSERVABILITY.md`, `POLYGLOT_RUNTIME_RUNBOOK.md`

Only the service worker RPC includes the new observation. User allowlists, permissions, metrics secrets, network access and model activation remain unchanged. Source implementation is separate from runtime acceptance.


## CPU speech process containment · 2026-12-15

- `services/model-training/speech.py`, `neural.py`
- `compose.speech.yaml`, `infra/terraform/local/speech.tf`, `main.tf`
- `docs/operations/SPEECH_PROCESS_LIFECYCLE.md`

Existing socket and registered model identities are preserved. No SQL migration, activation, test or CI change.


## Marketplace review, publication and private governance · 2026-12-15

- `supabase/migrations/20261215001600_marketplace_governance.sql`
- `apps/core-api/marketplace_governance.py`, `library_api.py`, `offline_api.py`, `web_marketplace.py`, `web_library.py`, core and compatibility Dockerfiles
- `apps/web/src/lib/library.ts`, `marketplace.ts`, `apps/web/src/app/api/ai/library/route.ts`
- `apps/web/src/components/app-shell/installations.tsx`, `project-library.tsx`, `template-contents.tsx`, `marketplace-governance.tsx`, `marketplace-workspace.tsx`, plus marketplace navigation/module entry points
- `native/desktop/src/workspace-marketplace.ts`, `workspace-template-governance.ts`, `workspace.ts`
- `native/apple/Sources/MarketplaceGovernance.swift`, `Installations.swift`, `Templates.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/MarketplaceGovernance.kt`, `Installations.kt`, `Templates.kt`

See [MARKETPLACE_GOVERNANCE.md](MARKETPLACE_GOVERNANCE.md) for exact review, receipts, supported definitions and pending acceptance.


## Bounded sampled video intervals · 2026-12-15

- `supabase/migrations/20261215001700_video_intervals.sql`
- `apps/core-api/video_interval_contracts.py`, `video_interval_media.py`, `video_interval_worker.py`
- Existing graph media review/routing/planner, neural job/worker, workflow and authenticated RPC modules; core/compatibility Docker source lists and explicit context allowlist
- `services/model-training/video_intervals.py`, `neural.py`, `Dockerfile.neural`, `.dockerignore`
- Next `video-intervals.ts`, `video-interval-panel.tsx`, neural/workflow bridges and shared attempt contract
- Python `web_media.py`; Tauri `video-interval-media.ts`; SwiftUI `VideoIntervalMedia.swift`; Compose `VideoIntervalMedia.kt`, each integrated into the existing neural media panel

Exact operation/readiness/receipt boundaries and remaining source are in [VIDEO_INTERVAL_CONTINUATION.md](VIDEO_INTERVAL_CONTINUATION.md). No validation or CI safeguards were modified.


## Capability policy visibility · 2026-12-15

- `supabase/migrations/20261215001800_capability_policy_visibility.sql`
- `apps/core-api/capability_policy.py`, `hybrid_routes.py`, `neural_media.py`
- Core `Dockerfile` and `.dockerignore` inclusion
- [CAPABILITY_POLICY_VISIBILITY.md](CAPABILITY_POLICY_VISIBILITY.md)

The existing retained application contracts consume these policy-aware rows. No second authorization or entitlement service was created.


## Concrete connector registry and credential lifecycle · 2026-12-15

- `supabase/migrations/20261215001900_connector_lifecycle_registry.sql`
- `apps/core-api/connector_contracts.py`, `connector_registry.py`, `github_profile.py`, `github_sync.py`, `orcid_profile.py`, `gemini_byok.py` and `main.py`
- Existing authenticated RPC, Go/gRPC fixed routes, core/compatibility source lists and context exclusions
- `apps/core-api/web_connectors.py`, `web_ai.py`, `python_web.py`
- Next `lib/connectors.ts`, `lib/gemini-connection.ts`, connector BFF/panel, integration module, existing GitHub/ORCID callbacks, caller-key forms and server bridges
- SwiftUI `ConnectorModels.swift`, `Connectors.swift`, native API/application integration and caller-key scope
- Compose `Connectors.kt`, native API/application integration and caller-key scope
- Tauri `workspace-connectors.ts`, `workspace.ts`, narrow Rust session routes and `open_connector` browser handoff

[CONNECTOR_LIFECYCLE.md](CONNECTOR_LIFECYCLE.md) records exact scopes, credentials, receipts, native state fencing and pending acceptance.


## Retained graph monitoring beyond the recent window · 2026-12-15

- `supabase/migrations/20261215002000_retained_graph_observability.sql`
- `apps/core-api/graph_observability.py`, `ops_dashboard.py`
- `docs/operations/GRAPH_OBSERVABILITY.md`

This forward source extends the existing service-only observation and dashboard. Complete retained candidate counts, bounded sampled detail, conservative unavailable coverage and unresolved-work warnings remain independent from execution and settlement authority. Preceding019 is confirmed at remote `c6f513db2f43dd035eedb1db97bd5d8a96b7fc76` with equivalent local `fd9a14f98828657011fb191f8b16382a98e2a9a5`. No validation, CI or migration history was modified.


## Source-linked caption regeneration · 2026-12-15

- `supabase/migrations/20261215002100_caption_regeneration.sql`
- `apps/core-api/caption_regeneration.py`, `caption_revisions.py`, `workflow_api.py`, `offline_api.py`
- `apps/core-api/web_caption_regeneration.py`, `web_media.py`, core/compatibility Dockerfiles and source context allowlist
- Next `lib/caption-contracts.ts`, `lib/caption-regeneration.ts`, caption/regeneration panels, workflow command/schema and authenticated proxy
- Existing native caption panels plus regeneration controls in Tauri, SwiftUI and Compose
- [CAPTION_REGENERATION.md](CAPTION_REGENERATION.md)

No inference queue or blanket regeneration consent is added. Adoption uses a separately completed job receipt, exact current-head review and immutable command identity.020 remote delivery is confirmed at `93c2af5c3867bcb95fbd8b5fafab2ad6d390c102` with equivalent local checkpoint `a87a96ff1e5fef6ea44adc03ac84147970475384`.


## Tauri reviewed DOI research intake · 2026-12-15

- `native/desktop/src/workspace-research.ts`, `workspace-connectors.ts`, `workspace.ts`
- `native/desktop/src-tauri/src/session.rs`
- [DESKTOP_RESEARCH_INTAKE.md](DESKTOP_RESEARCH_INTAKE.md)

The existing Python local research/citation lifecycle is unchanged. The native bridge constructs only the supported exact request and keeps its Rust-owned session out of the webview. Preceding021 delivery is confirmed at remote `82df0daa0d183f1598906b26ef17f2d8b84018ff`, equivalent to local `a041577ac817ac5f155188d3aa529e38078149f8`.

## Exact managed training source · 2026-12-15

- `supabase/migrations/20261215002200_managed_model_training.sql`
- `apps/core-api/training_contracts.py`, `model_training.py`, `training_worker.py`, `web_training.py`
- Existing job kinds, compute/role contracts, worker observability, fixed Go/gRPC/native routes, core installer and image/context source closure
- `services/model-training/training_server.py`, `managed_training.py`, `train.py`, `Dockerfile`
- Next training contracts/BFF/workspace/navigation and Tauri/SwiftUI/Compose Training controls
- `compose.training-managed.yaml`, `compose.training-managed-cuda.yaml`, `compose.metrics.training.yaml`
- `infra/terraform/local/training.tf`, shared service, GPU and private operations definitions
- [MANAGED_TRAINING.md](MANAGED_TRAINING.md)

Preceding native research delivery is confirmed at remote `6549f3f9fddb11c0ab33120a8aa00c2f9432e78c`, equivalent to local `cf053f8e3d6d04ac4581858692411e972b5a458f`. The existing branch/checkpoint refs preserve both. Prepared022 does not activate profiles, artifacts, services or training jobs.

## Internal invoice adjustments and complete bounded audit access · 2026-12-15

- `supabase/migrations/20261215002300_internal_invoice_adjustments.sql`
- `apps/core-api/billing_contracts.py`, `billing.py`, `web_billing.py`
- Existing authenticated RPC allowlist, retained compatibility installer and image/context source closures
- Next `lib/billing.ts`, billing BFF and billing panel
- Tauri `workspace-billing.ts` and focused administration entry
- SwiftUI `BillingView.swift` and Compose `BillingPanel.kt`
- [INTERNAL_INVOICE_LIFECYCLE.md](INTERNAL_INVOICE_LIFECYCLE.md)

The existing billing endpoint and shared013 entitlement revision remain authoritative.022 delivery is confirmed at remote `776069ae96c71d77982818b9f3eb745d50c98c2f` with equivalent local `b7a70749cdd495535d5bbab93f51cb94f17454c8`. No external payment or infrastructure operation is performed.

## Explicit local frontend selection · 2026-12-15

- `infra/terraform/local/frontend.tf`, `main.tf`, `speech.tf` and `variables.tf`
- Both environment examples and the local Terraform README
- [LOCAL_FRONTEND_CONSOLIDATION.md](LOCAL_FRONTEND_CONSOLIDATION.md)

No SQL, Terraform state or live service is changed.023 delivery is confirmed at
remote `c8acc7b64c1bb8514710422e0de757bf18afd92c` with equivalent local checkpoint
`c74fe380301d66f80b1815e6af09b7270dd4e146`. Retained Python compatibility remains
available only when explicitly selected.

## Exact retained knowledge lifecycle · 2026-12-15

- `supabase/migrations/20261215002400_knowledge_lifecycle.sql`
- `knowledge_lifecycle.py`, `knowledge_lifecycle_contracts.py`, `web_knowledge_lifecycle.py`
- Existing context/ingest/workflow and maintenance modules; fixed API bridges
- Next lifecycle DTO/BFF/panel plus Tauri/SwiftUI/Compose focused controls
- Existing image source closures, launcher and `compose.knowledge-retention.yaml`
- `infra/maintenance/knowledge-retention.py` and optional timer/service definitions
- [KNOWLEDGE_LIFECYCLE.md](KNOWLEDGE_LIFECYCLE.md)

All historical SQL and staging identities remain unchanged. Frontend consolidation
is confirmed at remote `a10aea99d043c19d099cee8f45c79c2a507f9923` with equivalent
local checkpoint `856b6014f7723d422211451bcb6138e98b14ab41`.025 artifact attestation
is a separate reserved forward migration, not part of024.

## Attested semantic source and vector publication · 2026-12-15

- `supabase/migrations/20261215002500_semantic_artifact_attestation.sql`
- `apps/core-api/semantic_artifacts.py`, `semantic_embeddings.py`, `semantic_service.py`
- Existing knowledge/semantic workers, knowledge API and semantic image/requirements
- Nonactivating `semantic-artifact.example.json` and environment placeholders
- Existing Compose, launcher and local Terraform semantic profile
- `invitation_service.py` local TLS manual-preview correction
- [SEMANTIC_ARTIFACT_ATTESTATION.md](SEMANTIC_ARTIFACT_ATTESTATION.md)

024 is confirmed at remote `b012fa8c65c7cbc70b74426d2d417cc1fd879a8e` with equivalent
local checkpoint `cdca0aa4f5ac1ac888475b8f2bb529413bc5e905`. No existing migration
SQL or recorded identifier was rewritten. Actual artifact and runtime acceptance
remain external gates; next source work includes hard compute cancellation.


## Native audit activity continuation · 2026-12-15

Tauri, SwiftUI and Compose now consume the existing authenticated workspace and
organization audit reads with current owner/admin scope, precise timestamp/UUID
pagination, bounded filters and explicit private page export. Scope is checked
again before display/export; stale-session and foreground changes discard
responses. The page is content-free event metadata and is not a complete audit
archive or a new execution receipt. Details and source paths:
[NATIVE_AUDIT_ACTIVITY.md](NATIVE_AUDIT_ACTIVITY.md).

This unit adds no migration or native privilege. Hard semantic-process
cancellation, operational backup/recovery and streamed PCM continuation remain
separate implementation units. Runtime acceptance and external activation,
native builds/distribution and production deployment remain pending. Broad
phase/AAI/technology completion is not asserted; prohibited validation and CI
operations were not performed.


## Cataloged backup and recovery continuation · 2026-12-15

The existing backup/archival entrypoints now publish exact immutable catalogs,
cover the current private Storage buckets, verify complete remote ciphertext
readback and support reviewed local-retention plans with interrupted-intent
recovery. Disposable restore remains isolated and separately authorized.
The source runbook connects draining, original reservations, erasure constraints,
migration reconciliation and schema-compatible immutable-image rollback.
Implementation paths and concrete bounds:
[BACKUP_RECOVERY_SOURCE.md](BACKUP_RECOVERY_SOURCE.md).

This Phase21 unit adds no migration and performs no backup, restore, deletion,
transfer or service operation. Runtime acceptance, external archive/key/export
dependencies, activation and production deployment remain pending. Semantic
process cancellation and streamed PCM continuation are still independent source
work. Broad completion is not asserted; prohibited validation and manual CI were
not performed.


## Bounded semantic process continuation · 2026-12-15

Private semantic computation now uses a fresh attested CPU child per request,
bounded IPC/process resources and one admission slot retained through confirmed
group reaping. Disconnect, shutdown and deadlines stop the child; uncertainty
blocks replacement admission. The existing025 artifact/source/vector evidence
and database contracts remain unchanged. Selected knowledge/local/Gemini context
deadlines are aligned across Core, Go/gRPC and all retained clients. Source,
limits, affected files and the local HTTPS availability correction:
[SEMANTIC_PROCESS_LIFECYCLE.md](SEMANTIC_PROCESS_LIFECYCLE.md).

No migration or model artifact is added. Runtime acceptance, actual approved
artifacts, external activation and deployment remain pending. Streamed PCM026
and controller outcome/recovery027 are independent unfinished source increments.
Broad completion is not asserted. No prohibited validation, manual CI or runtime
activation occurred.

## Graph draft and exact-operation discovery policy · 2026-12-15

The existing Python graph planner now filters proposed tool, knowledge, media and Gemini capability hints through current actor/workspace discovery restrictions. Busy but policy-eligible registered media remains a proposal candidate, not an admission or grant. Exact tool, knowledge and media previews reject the matching feature restrictions before constructing an eligible operation review. Local and Gemini model previews for both graph drafts and retained graph nodes respect the agents restriction; disabled local inference does not invoke the tokenizer. Existing grant reads, cancellation, receipts, strict-free readiness, PostgreSQL admission and worker fencing are unchanged. This is an AAI-03/06/09, Phases 11/13/19 and S5 discovery-policy source increment in `apps/core-api/graph_routing.py` and `apps/core-api/hybrid_routes.py`; it adds no migration or new authorization authority. Runtime acceptance remains pending. No validation, CI operation, activation or deployment was performed.

Recovery provenance: original prepared commit `5bbf72688c5699e587cc6305621d2d922b6513ae`, common ancestor `a10aea99d043c19d099cee8f45c79c2a507f9923`, reconciled parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`. Both Python source blobs were unchanged from the common ancestor; the exact prepared blobs are retained. All concurrent knowledge024, semantic025, native audit, backup/recovery and semantic containment source is preserved. The commit containing this record is the reconciled source revision; independently confirm branch delivery. No new migration. Remaining source gaps include streamed PCM and broader phase/AAI/stack work. Runtime acceptance remains pending.

## Semantic in-flight source fencing and shutdown · 2026-12-15

The existing semantic worker now uses the current fenced knowledge-ingest read before computation, every five seconds during the bounded private embedding request, and again before atomic publication. A changed source or unavailable authority cancels the pending HTTP computation and suppresses publication; an unavailable authority leaves the lease for durable recovery rather than immediately retrying a possibly revoked operation. The concurrent guard takes precedence over a completed response. Semantic worker shutdown disconnects active private requests without treating coroutine cancellation as native process release. The existing single-slot process supervisor still owns hard termination, confirmed reaping and conservative retention when release is uncertain. Existing024/025 source, artifact, vector and atomic publication contracts remain authoritative; no new migration, ledger or execution grant is introduced. Applies to Phase12/17, AAI-06/07/09 and S5/S6. Source paths: `apps/core-api/knowledge_worker.py`, `apps/core-api/semantic_worker.py`. Runtime acceptance remains pending. No prohibited validation, CI activity, model activation or production operation was performed.

Entitlement recovery is independently confirmed at remote `2d0c9a32fbdcf46c9154da9985dc4c8171015d22` (parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`); both Python blobs exactly match prepared `5bbf72688c5699e587cc6305621d2d922b6513ae`. Native audit, backup/recovery, semantic process containment and forward024/025 are retained. Streamed PCM026 and controller outcome/recovery027 remain separate concurrent continuation units. Broad phase, AAI and stack completion is not asserted.

## Exact context-aware local planning and evidence packing · 2026-12-15

The local objective engine now selects prospective planner slots from the existing output budget and role policy, measures the complete planner prompt with the loaded tokenizer before any inference reservation, and uses a direct answer only when that prospective planner is known not to fit. Other measurement/route/authorization failures fail closed. Existing positional checkpoint reservations preserve the historical slot allocation on resume; older snapshots without these grants retain their legacy rule. Specialist and synthesis preparation preserves the previous packing when eligible, can use the full bounded transport envelope for a longer required objective, and performs at most four exact non-generative measurements while reducing only optional reference/evidence excerpts after a context overflow. Required objectives, system instructions, tool evidence and existing model identity are not shortened or changed. A pre-dispatch specialist context limit leaves that task incomplete while independent branches can continue. The final measured payload is bound to the single existing inference reservation and independently rechecked on dispatch; outer exact-authorized graph model calls retain their original single-call prompt unchanged. No provider transfer, second scheduler, ledger or migration is introduced. Source: `apps/core-api/local_agent.py`. Applies to AAI-02/03/05/07, Phases08/10/13/17 and S5/S6. This does not remove existing API byte limits or enable arbitrary long-context execution. Runtime acceptance remains pending; no prohibited validation, CI activity, activation or deployment was performed.

The semantic in-flight fencing/shutdown unit is confirmed on PR90 at `d28c2624db6706ead719a733220b7945222c6179`. All earlier migrations, including knowledge024 and semantic025, and their source contracts are preserved. Streamed PCM026, graph outcome/recovery027 and broader source requirements remain distinct continuations; no whole phase or sprint is marked complete.

### Confirmed continuation — workspace audit category parity, 2026-12-15

Remote PR #90 source commit `63ac6e02adc0f8a44792eb2f33fdca30f44874a5` (parent `96b52af6b32e39e4a6999b2883134edbb732ce1b`) adds scoped exact category filtering to the existing Python workspace audit endpoint, Next.js activity page/BFF, Tauri/Rust, SwiftUI and Compose. Existing workspace RLS, current owner/admin checks, category-bound paging and reviewed native export remain authoritative. See `docs/migration/NATIVE_AUDIT_ACTIVITY.md` and the integration implementation record for the changed files. No new migration, producer, permission, activation or runtime acceptance. Graph authorization/revision event production, broader audit reconciliation and the remaining roadmap work stay open. The previous prepared entitlement commit `5bbf72688c5699e587cc6305621d2d922b6513ae` was recovered at `2d0c9a32fbdcf46c9154da9985dc4c8171015d22`; knowledge/semantic worker source is confirmed at `d28c2624db6706ead719a733220b7945222c6179`; exact local planning at `96b52af6b32e39e4a6999b2883134edbb732ce1b`. Preserve all earlier migrations and concurrent work. No validation, CI inspection, migration application or deployment performed.

### Local recovery-status projection — 2026-12-15

Extend `infra/backup/backup_catalog.py` with an operator-invoked `recovery-status DIRECTORY [--limit 1..128] [--approved-sha256 DIGEST]` command. It reads the existing bounded catalog inventory under the catalog lock, distinguishes immutable catalog evidence, local member presence/size, invalid catalogs, unsealed ciphertext, incomplete temporary entries, historical archive receipts and interrupted retention intents. Optional exact digest selection measures only the selected local ciphertext and reports nonzero exit on missing/failed verification. No network, decryption, database access, restore, deletion, retention replay or service activation. The report labels source context operator-declared, never treats size checks as integrity proof or historical receipts as current remote durability, and leaves recovery approval and managed-platform acceptance separate. Scope: Phase 21 / AAI-09 / operational source; broad source and runtime acceptance remain open. `infra/backup/README.md`, `docs/operations/BACKUP_RECOVERY_RUNBOOK.md` and `docs/migration/BACKUP_RECOVERY_SOURCE.md` document the existing catalog extension. No command, backup, restore, migration or validation was executed.

## Confirmed continuation checkpoint · 2026-12-15

PR #90 remote source HEAD was independently read as `b43717eb69f8755661f24ec78b2b8adf6a711727`, tree `eb8f69c3ab4e8f32ab4e7aa663aedc3b31d7ee59`. The recovery-status source unit adds no migration. Entitlement recovery `2d0c9a32fbdcf46c9154da9985dc4c8171015d22`, semantic worker fencing `d28c2624db6706ead719a733220b7945222c6179`, local planning `96b52af6b32e39e4a6999b2883134edbb732ce1b`, workspace audit filters `63ac6e02adc0f8a44792eb2f33fdca30f44874a5` and audit documentation `816a74666f87a7226a9adf048c0e1d8fd154a781` remain ancestors. Preserve all concurrent work. Source gaps: streamed PCM026 and graph outcome/recovery027 (separate recorded continuation units), graph authorization/revision audit-event production and the outstanding broader phase/AAI/technology requirements. Do not allocate conflicting migration identities, interpret prior source as runtime acceptance, or reconstruct erased data. Runtime, external dependencies, activation and production deployment remain independently pending. No prohibited validation, CI inspection, migrations or operational actions occurred.


## Streamed PCM caption continuation · 2026-12-15

The exact `captions-stream` graph operation extends finite uncompressed PCM
WAV/AIFF captioning to at most 600 seconds and 32 MiB using an authenticated,
unlinked bounded spool and at most 30 immutable sample ranges. Each range has
one fenced generator attempt, a durable private checkpoint and independently
verified input/output bytes. The existing neural worker and root resource
ledger remain authoritative. The reviewed completion window, deployment,
source version/SHA, ranges, generation limits and private destination all stay
inside the independent exact media authorization; root expiry is never extended.

Next.js, retained Python compatibility, Tauri, SwiftUI and Compose expose exact
review, progress, partial export and 32-cue pages for larger caption histories.
Per-parent limits distinguish legacy 128-cue/16-KiB tracks from the streamed
2,048-cue/256-KiB profile. Generated-track adoption and user text edits preserve
source/timing/receipt identity and require explicit confirmation. Bounded
caption-append transport and temporary container storage are integrated.

Prepared forward migration 026 preserves all original SQL and staging identities.
Source contracts and concrete limits: [STREAMING_PCM_CAPTIONS.md](STREAMING_PCM_CAPTIONS.md). This unit does not enable
compressed long-form audio or continuous video understanding. Controller
outcome/recovery 027 and remaining project/native dependencies are separate
source work. Source implementation, external dependencies, runtime acceptance,
activation and production deployment remain distinct. No prohibited validation,
manual CI, migration application, model activation or deployment was performed.

Key 026 paths: `apps/core-api/streaming_pcm.py`,
`streaming_caption_media.py`, `streaming_caption_worker.py`, existing
`graph_media_authorization.py`/`graph_routing.py`/`hybrid_routes.py`,
`neural_media.py`/`neural_worker.py`, `caption_revisions.py`/
`caption_regeneration.py`, `workflow_api.py`/`offline_api.py`,
compatibility web media/caption/routes and private transports. Generator support
is `services/model-training/pcm_caption.py` plus `neural.py`. Next.js uses
`apps/web/src/lib/streaming-captions.ts` and existing caption, neural, route and
long-form panels. Native implementations add `StreamingCaptionMedia.swift`,
`StreamingCaptionMedia.kt` and `streaming-caption-media.ts` with their existing
caption/route/session controls. Docker, Compose and local Terraform carry the
same code and temporary-storage bounds. `docs/DATABASE_MIGRATIONS.md` records the
prepared017–026 inventory omitted by older checkpoints. No historical migration
or applied identifier was rewritten.


## Graph outcome and retained attempt continuation · 2026-12-15

Prepared migration027 corrects the existing graph dependency projection, root
outcomes and fair controller scan. Current fenced work remains running;
uncertain local, Gemini and media effects remain blocked for reconciliation,
including after cancellation or expiry. Cancellation markers participate in
partial fan-in readiness. Content-free, append-only attempt tombstones prevent
erased jobs from appearing unadmitted and being replayed under an old grant.
Retained independent provider receipts can still resolve their exact requests;
missing local/media proof does not become a refund or manufactured success.

Bound roots without operation grants may receive the existing bounded advisory
observation. This confers no execution consent. Per-root subtransactions isolate
projection errors while advancing the existing fairness cursor. The018 outer
capability-policy observation filter is preserved. Existing workers, ledgers,
quotas, dispatch fences and human authorization remain authoritative.

Contract, affected files and remaining erased-proof limits: [GRAPH_OUTCOME_RECOVERY.md](GRAPH_OUTCOME_RECOVERY.md).
Source implementation of this unit does not establish runtime acceptance.
Project task dependencies028 and immutable final-synthesis successors029 remain
separate source increments, along with remaining native/data and long-form
compressed-media work. External model/provider dependencies, acceptance,
activation and production deployment stay separate. No tests, verification
builds, lint/type/format checks, browser/database validation, migration replay,
manual CI operations, service activation or deployment were performed.

027 files: `supabase/migrations/20261215002700_graph_outcome_recovery.sql`,
`apps/core-api/graph_adaptation.py` and
`docs/migration/GRAPH_OUTCOME_RECOVERY.md`, plus synchronized continuation and
migration inventory records. Existing canonical client statuses remain valid;
optional root reconciliation and erased-attempt metadata supply retained facts.


## Retained desktop project-board continuation · 2026-12-15

Tauri now exposes the existing15 project-board actions through typed native
controls and the fixed Rust-owned library bridge. Explicit reviews bind actor,
workspace, board revision, participants and exact shared artifact content.
Server-returned changes are checked before confirmation; unconfirmed mutations
are not replayed. Private version selection, author-approved replacement,
membership, assignees, due dates, state changes and deletion reuse existing backend
contracts. Visibility and scope changes clear private state and pending reviews.

Source paths, limits and receipt distinctions: [TAURI_PROJECT_BOARDS.md](TAURI_PROJECT_BOARDS.md).
This interface adds no migration or execution authority. Task dependency028 and
Tauri deterministic Data Studio integration remain separate source increments.
Runtime acceptance, native builds/distribution, external activation and deployment
remain pending. No tests, verification builds, checks, browser/database validation,
manual CI operation or runtime activation occurred.

Project-board paths: `native/desktop/src/project-board-contracts.ts`,
`native/desktop/src/workspace-projects.ts`, narrow `workspace.ts` Studios mount,
and `docs/migration/TAURI_PROJECT_BOARDS.md`. No backend, bridge, dependency,
privileged command or package change belongs to this interface snapshot.


## Retained desktop Data Studio continuation · 2026-12-15

Tauri now exposes the existing deterministic CSV profile and local interpretation
through a dedicated fixed Rust bridge selector. Explicit review captures the
complete bounded CSV/question, actor/workspace and output ceiling. The UI displays
the server's profile, exact decimal strings, local output and incomplete task/
usage evidence; visibility and scope changes discard private state and stale
results. The existing artifact draft and version lifecycle handle chosen output.
No native statistics implementation, new backend, grant, importer or provider is
introduced. [Source contract and files](TAURI_DATA_STUDIO.md).

This source increment adds no migration or model artifact. Actual model
availability, runtime acceptance, native build/distribution, activation and
production deployment remain pending. Task dependency028, synthesis successor029,
governance audit030 and remaining source reconciliation continue independently.
No prohibited validation, CI activity, model request or operational action ran.

Data Studio paths: `native/desktop/src/workspace-data.ts`; narrow `dataContext`
selector in `native/desktop/src-tauri/src/session.rs`; existing Studios mount in
`native/desktop/src/workspace.ts`; `docs/migration/TAURI_DATA_STUDIO.md`. The
existing Python profiler remains the only statistics implementation.


## Project task dependency continuation · 2026-12-15

Prepared migration `20261215002800_project_task_dependencies.sql` adds bounded
prerequisite sets to the existing project tasks and board revision contract.
The authenticated backend derives readiness, unavailable prerequisites, allowed
transitions, dependency-edit permission and discard permission. Exact command
UUIDs bind actor, workspace, board, task, revision, complete prerequisite set and
explicit consent in existing immutable audit history. Changed sets advance the
board once; exact no-ops and idempotent replays have distinct confirmed receipts.
No task edge authorizes agent execution or an external effect.

Next.js, retained Python compatibility forms, Tauri, SwiftUI and Compose now
present those authoritative facts and exact prerequisite reviews. The response
receipt is kept separate from a potentially newer board snapshot. Scope changes
clear private state; native and browser clients fence or cancel stale requests.
Python forms retain CSRF and current-user binding. Source contracts, affected
files and retained limits: [PROJECT_TASK_DEPENDENCIES.md](PROJECT_TASK_DEPENDENCIES.md).

This unit is source implemented; overall source requirements remain incomplete.
Runtime acceptance, external activation, native signing/distribution and
production deployment remain pending. Approved model artifacts and live provider
eligibility remain external dependencies. No tests, builds, checks, browser or
database validation, migration replay, manual CI inspection or runtime activation
were performed. Historical migrations and both66000 originals are unchanged.
Next units: immutable final-synthesis successor029 clients, graph governance
audit030, and bounded neural process supervision with conservative resource release.

## In-flight source authority for streaming PCM · 2026-12-15

Extend the delivered026 source without changing any reviewed operation, range, resource or database contract. The existing private source resolver is re-read before, every five seconds during, and after the bounded source transfer; current actor/workspace/source version and worker fence must still match. The same existing fenced neural context read guards each consumed PCM socket invocation. On lost or unavailable authority, computation is disconnected, publication is suppressed, and a consumed attempt is conservatively left for existing durable reconciliation rather than replay. Concurrent observed authority loss takes precedence over completed work. The outer guard remains within the exact original grant and job deadlines. Anonymous spools close after the transfer task is cancelled and joined; no native release is inferred from coroutine/socket cancellation. Source files: `apps/core-api/streaming_pcm.py`, `apps/core-api/graph_media_authorization.py`, `apps/core-api/streaming_caption_worker.py`. Applies to Phase16/17, AAI-06/07/09 and S5/S6. Existing026/027/028 and prior source units are preserved. Separate concurrently recorded029 final-synthesis successors and030 governance audit identities remain reserved; no competing migration is introduced. Runtime acceptance and external activation remain pending. No tests, validation commands, CI inspection, migration application or operational actions were performed.

## Graph recovery observability · 2026-12-15

Forward migration `20261215003100_graph_recovery_observability.sql` extends the existing 020 service-only observer using 027's authoritative root uncertainty predicate and retained attempt tombstones. Counts are derived in one statement snapshot. Older roots with unresolved historical proof, receipt uncertainty or retained provider holds remain in the complete candidate population. The v3 identity-free response adds complete reconciliation-required, older reconciliation-required and explicit history-unresolved counts; detailed node states and erased-attempt counts remain bounded samples. Erased historical execution is not treated as current execution or released evidence. The workflow exporter validates the v3 contract and the private operations dashboard shows a separate complete reconciliation alert. Older observer schemas fail closed rather than report missing coverage as zero. Source files: `apps/core-api/graph_observability.py`, `apps/core-api/ops_dashboard.py`. Applies to Phases 13/21, AAI-07/09 and S5/S8. No new execution ledger, scheduler, privilege, data disclosure, or authorization. Preserve 029 and 030 as independently recorded concurrent continuations; 031 follows 027 and does not replace those changes. Runtime acceptance and deployment pending; no verification commands, tests, builds, CI inspection or migration application performed.

## Retained graph outcome presentation · 2026-12-15

Extend 027 and 031 without changing execution authority. The existing Python graph projection distinguishes an erased attempt from a live job: its current execution state is history-erased, its historical state remains separate, and unresolved effects still take precedence. An erased attempt cannot appear ready or have a current job identity. The shared projection is also used by the identity-free operator observer. Next.js, Python compatibility, Tauri, SwiftUI and Compose present authoritative reconciliation reasons, omitted work and historical-attempt evidence separately from live execution. New node approval/preview and single-node cancellation controls are suppressed for erased attempts; branch cancellation and grant revocation remain available under the existing backend contracts. No erased data is reconstructed, no new grant is created and no migration is added. Source: `apps/core-api/graph_routing.py`, `apps/core-api/graph_observability.py`, `apps/web/src/components/app-shell/route-chooser.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveRouting.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`, `apps/core-api/web_ai.py`. Phase13/20/21, AAI-07/08/09, S5/S7/S8. Concurrent029/030 remain reserved. Runtime acceptance, activation and deployment remain pending. No prohibited validation was run.

### Current objective wait presentation (2026-12-15)

The shared graph read projection exposes bounded, overlapping `objective_waits` derived from authoritative current node states: dependencies, authorization, resources, and released-evidence waits. It does not replace `objective_state`, alter a grant, introduce a durable ledger, or infer eligibility. Settled and expired roots do not acquire new waiting states. Reconciliation still takes precedence for the root; separately waiting branches remain visible. The official Next.js dashboard, Python compatibility profile, Tauri, SwiftUI and Compose consume the same backend facts. Operator metrics expose per-reason **sampled** root counts, which can overlap and must not be summed as a complete candidate count. Source implementation only; no validation, migration application, or runtime acceptance. No migration required; concurrent 029/030 remain reserved.

## Confirmed source continuation checkpoint · 2026-12-15

The current continuation started after the already delivered 026 streamed PCM,
027 graph outcome recovery and 028 project-dependency source at
`49fe04f91849388c7b25c3960b84ab1df322f47d`. Those migrations, the prior
entitlement, semantic, native audit and backup/recovery source, and concurrent
Tauri project/data work are retained.

Independently confirmed on PR #90:

| Commit | Increment |
| --- | --- |
| `f163450315cec09bce556d6e3bf841d0a1411892` | In-flight private PCM transfer and consumed chunk authority fencing, original deadlines and conservative reconciliation. |
| `e4c8d561a8c7e343e0ceb32b273b3426220edc94` | Migration 031, complete retained reconciliation counts, historical uncertainty and identity-free observer v3 with bounded samples. |
| `e5bee59c7cc6c8981914d566e46a1f2c680d0c06` | Retained erased-attempt and root reconciliation presentation across the official Next.js, compatibility Python, Tauri, Apple, Android and operator clients. |
| `74cba88b401ed9a49f6c3d18693cff9a34bc30da` | Shared overlapping current objective waits and sampled per-reason operator counts across those same clients; canonical durable outcomes unchanged. |

The confirmed functional-source head before this documentation checkpoint is
`74cba88b401ed9a49f6c3d18693cff9a34bc30da`, tree
`e4c56c71d4c62f4dd5a05034f0a5e11dc401d5dc`. This checkpoint changes
documentation only. Verify its resulting remote head separately. No historical
acceptance boxes or derived verified-task counts are changed.

029 final-synthesis successor and 030 graph governance audit were already
recorded as separate concurrent working units. Their prepared working source
was not available in this execution, and their delivery was not established.
Do not allocate their identities to another migration or infer their completion.
Reconcile those exact units against the live branch before publication, including
independent final model review, graph authorization/revision audit producers,
and retained native presentation. The 031 observer extends 027, not either
reserved migration. Maintain numerical migration ordering and do not apply or
replay migrations as part of this source continuation.

The overall Phase 04–21, AAI-01–09 and mandatory technology-stack source program
remains incomplete. Continue from the actual branch head with outstanding
neural process supervision/release and remaining phase/AAI/stack requirements
after reconciling the concurrent units. No new testing phase or runtime
acceptance claim is introduced. No tests, builds, lint, formatting or type
checks, browser/database verification, migration application/replay, CI
inspection or triggering, deployment, operations or external activation were
performed. PR #90 remains open, draft, and unmerged.


## Offline neural generator process containment

Source for Phases 16/17/21, AAI-06/07/09 and S5-07/S6-02/S6-03/S8-01/S8-04 now
supervises the bounded image, audio, video and PCM child through process-group
exit and reaping. Complete output frames require confirmed local collection;
uncertain collection prevents new admission on that supervisor. The broker
requires the capability in its private readiness check. Source and limits:
[neural process lifecycle](../operations/NEURAL_PROCESS_LIFECYCLE.md). Runtime acceptance, activation and deployment
remain pending. The next independent checkpoint is a durable single-invocation
barrier and attempt-bound release settlement. Reserved 029/030 are absent from
the fetched branch and no prepared source was present in this workspace. Their
recorded concurrent source still requires reconciliation.

## Unit 032 · attempt-bound neural single invocation

- `apps/core-api/neural_worker.py`
- `supabase/migrations/20261215003200_neural_invocation_settlement.sql`
- `docs/operations/NEURAL_PROCESS_LIFECYCLE.md`

The ordinary single-invocation path consumes an immutable attempt/fence and
request-digest dispatch barrier before generator transfer. Ambiguous transfer
or response loss is retained as uncertain and is not automatically replayed.
Only the same dispatch identity can publish, after confirmed process reaping
and verification of the original compute allocation. Existing neural reads
surface the bounded attempt release state. Unit 032 is independent of reserved
029/030 and does not alter 026 streaming or the long-form/video ledgers.

## Unit 036 · failure-aware adaptive graph recovery

Source: `apps/core-api/graph_adaptation.py`. Applies to Phase 13/17/21, AAI-04/05/09 and S5-05/S6-01. The existing durable graph observer uses terminal error evidence before generic node-state labels, distinguishes quota/budget exhaustion and dependency failures, and avoids replacing a descendant with the same failed prerequisite. Local replacement proposals preserve other pending local output ceilings, can reduce only the replacement's output ceiling, and select larger known context capacity for explicit local context overflow (or a different registered model if the previous capacity is unknown). Candidate device identities are required and independent placements are preferred. PostgreSQL remains authoritative; suggestions neither reserve resources nor grant execution. Exact review, measurement, entitlement, fencing and revision activation still apply. No migration or client contract change. Source only; runtime acceptance remains pending. No tests, validation commands, CI inspection, activation or deployment performed. Unit 035 and all existing migration history remain unchanged.


## Unit 037 · uncertain graph admission and checkpoint acknowledgements

Source: `apps/core-api/workflow_runtime.py`. Applies to Phases 05/13/14/21, AAI-05/09 and S5-05/S5-06. The existing workflow controller now preserves the authoritative lease on invalid or malformed acknowledgements of graph admission and checkpoint writes, rather than classifying a potentially committed transaction as a definite failure. Invalid read-only checkpoint snapshots still fail closed. A confirmed nonempty graph admission sends the existing optional, payload-free Redis wake hint; PostgreSQL claim, fencing, authorization and resource checks remain authoritative. No new RPC, migration, external service, grant or client contract. Existing recovery and checkpoint policies remain in force. Source implementation only; runtime acceptance remains pending. No tests, validation commands, CI inspection, activation or deployment performed.


## Unit 038 · shared LangGraph workflow wave coordination

Sources: `apps/core-api/workflow_runtime.py`, `apps/core-api/agent_graph.py`, `scripts/start_thinkframe.py`, `scripts/runtime_profiles.py`, `compose.workflows.yaml`, `.env.example`, and `infra/terraform/local/{main.tf,variables.tf,README.md}`. Applies to Phases 05/13/14/21, AAI-02/05/09 and S5-05/S5-06/S8-01/S8-02. The existing bounded agent graph driver coordinates the workflow worker's dependency-ready waves, including internal graph advancement; existing per-node execution, two-wide concurrency, cancellation, authorization, checkpoint and unknown-acknowledgement logic remain authoritative. Only an integer progress count enters LangGraph state. The driver rejects noninteger progress, does not retry effects or fall back after an enabled driver fails. Default behavior remains the custom Python loop. Independent opt-in: launcher `--workflows --workflow-langgraph` with the existing pinned LangGraph dependency installed, Compose `THINKFRAME_WORKFLOW_LANGGRAPH_ENABLED=true` using the existing image build extra, or local Terraform `enable_workflows=true, workflow_langgraph=true` with an appropriately built operator-provisioned image. The local model flag remains separate. No service activated, migration added, client contract changed, tests run, or runtime acceptance claimed.


## Unit 039 · dependency-closed recovery and available alternatives

Source: `apps/core-api/graph_adaptation.py`. Phases 13/17/21; AAI-04/05/07/09; S5-05/S6-01. Existing graph observation/proposal RPCs now defer adaptation during any authoritative activation blocker; candidate local placements must be available in the observed snapshot. Model/placement failures require an alternative to the known failed placement, and Gemini quota refusals may propose a separately reviewed local replacement within remaining independent resources. Prerequisites must be retained, released and reconciled. Partial synthesis proposals omit only after independent productive work has no remaining path, and retain a dependency-closed subset of released, non-erased evidence without changing attempted definitions. No new grant, reservation, RPC, migration or client contract; existing reviewed exact payload, tokenizer, authorization and PostgreSQL fencing remain mandatory. This does not implement reserved Unit 029's already-attempted final-synthesis successor or Unit 030's audit producers. Runtime acceptance pending; no implementation validation or activation performed.


## Unit 040 · fenced worker outcome reconciliation

Source: `apps/core-api/durable_worker.py`. Phases 05/13/14/17/21; AAI-05/07/09; S4-06/S5-05/S5-06/S8-04. The shared worker no longer maps unacknowledged worker RPC failures to a definite handler failure. When a handler or finish acknowledgement is uncertain, one bounded read of the authoritative durable job can classify a terminal/queued state only at the exact original job, actor, workspace, resource, attempt and fence. Absent or advanced state remains unknown; no mutation is replayed and the existing lease/reaper governs recovery. Worker-duration receipts stay bound to the original attempt, with the existing bound and explicit stale-receipt logging; no synthetic zero or retry is emitted. All inherited worker handlers use the shared behavior. No migration or client/API schema change; no new activation or validation performed. Runtime acceptance pending.


## Unit 041 · response-bound workflow operation accounting

Sources: `apps/core-api/{operation_resources,workflow_runtime,tool_registry}.py`. Phases 11/12/13/14/19/21; AAI-06/07/09; S4-01/S4-06/S5-06/S8-04. The existing fenced operation ledger now distinguishes dispatch from a validated response. The isolated Rust registry marks the actual send boundary and validated receipt before the post-response authorization check; scoped SQL knowledge retrieval marks the equivalent boundaries. Interrupted dispatched calls without a validated response record `outcome_unknown` rather than a definite failure or zero usage. A response may be accounted for even when current authorization blocks publication. Pure-operation retry policy, exact input digests, original attempt/fence attribution, Rust isolation and PostgreSQL receipt immutability remain unchanged. Stale accounting acknowledgements are explicitly reported without replay. No new migration, endpoint, client contract, provider or activation; runtime acceptance pending. No validation performed.


## Unit 042 · current graph authorization projection across five clients

Sources: `apps/core-api/graph_routing.py`, `apps/core-api/web_ai.py`, `apps/web/src/components/app-shell/route-chooser.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveRouting.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`. Phases 13/20/21; AAI-07/08/09; S5-05/S7-01–S7-06/S8-04. The existing backend projection separates explicit expired/revoked media dispatch windows, changed model/media review contracts, workspace policy blockers and authorized resource waits using the authoritative database blocker codes. An additive pending-node authorization overview counts current grants and operations requiring exact review, exposes partial authorization and reconciliation, and excludes completed, cancelled or erased attempts from current grants. Next.js, Python compatibility, Tauri, SwiftUI and Compose render the overview from the shared API; older responses remain compatible. Existing exact decision review, grant revocation, admission, source retention, cancellation and revision fencing are unchanged. No schema migration or audit producer; reserved Unit 030 remains unresolved. Runtime acceptance and native distribution pending; no validation, activation or deployment performed.


## Unit 043 · reviewed final-synthesis budget continuation before admission

Source: `apps/core-api/graph_adaptation.py`. Phases 13/17/21; AAI-04/05/07/08/09; S5-05/S6-01. The existing controller can now propose a bounded revision of an unattempted `finish` node when the authoritative local objective token-capacity blocker and remaining output ledger prove the reviewed output ceiling no longer fits. The proposal preserves every specialist definition and its dependency identities, requires retained/released evidence, excludes unresolved dependencies and other activation blockers, preserves unrelated pending output reservations, and requires an available registered placement plus positive remaining input capacity. It does not lower output on input exhaustion alone and neither admits nor grants inference. Acceptance changes the graph digest and requires fresh exact review, measurement and authorization. No migration or new endpoint; already-attempted synthesis remains immutable and reserved Unit 029 remains unresolved. No activation or validation performed; runtime acceptance pending.


## Unit 044 · exact admission and adaptation acknowledgement reconciliation

Sources: `apps/core-api/{graph_adaptation,workflow_runtime,tool_registry}.py`. Phases 05/13/14/21; AAI-04/05/07/09; S5-05/S5-06/S8-04. The graph controller rejects contradictory or duplicate node/job admissions, oversized combined receipt identities and self/root admission IDs as uncertain acknowledgements, rather than checkpointing them as confirmed. A lost or malformed adaptive-observation/proposal acknowledgement now triggers one bounded read under the original controller lease; only the same revision, graph digest and observation digest explicitly recorded by PostgreSQL can confirm the prior write. The write is never repeated. Advice remains separate from confirmed child admissions and the fair scanner retains recovery responsibility. Existing schema, source retention, resource gates, LangGraph driver, authorization and fences remain unchanged. No migrations or client contract changes; no activation or validation performed. Runtime acceptance pending.


## Unit 045 · resize a budget-blocked specialist before partial synthesis

Phases 13/17/21, AAI-04/05/07/09, S5-05/S6-04. `apps/core-api/graph_adaptation.py` uses the existing revision proposal RPC to reduce the output ceiling of a local specialist with no bound attempt when PostgreSQL reports a token-capacity blocker and output headroom is demonstrably insufficient. The proposal retains prerequisites and unrelated reservations, recommends an available placement, and requires renewed exact tokenizer measurement and authorization. Independent recovery candidates are considered before a budget-driven partial plan. Runtime acceptance pending. Attempted final-synthesis lineage and graph audit producers remain reserved.


## Unit 046 · reconcile workflow checkpoints under the original lease

Phases 05/13/14/21, AAI-04/05/07/09, S5-05/S5-06. `apps/core-api/workflow_runtime.py` reads the existing fenced PostgreSQL checkpoint once after a missing, malformed or contradictory write acknowledgement. Only the expected validated snapshot allows dependants or job completion to proceed. An unresolved outcome flows through the existing durable worker without repeating the checkpoint write or dispatching the operation again. The shared LangGraph wave driver uses the same result. Runtime acceptance pending.


## Unit 047 · reconcile workflow operation usage receipts

Phases 05/11–14/19/21, AAI-04/06/07/09, S5-05/S5-06/S5-08. Migration `20261216000200_workflow_receipt_reconciliation.sql` adds the service-only `reconcile_workflow_operation_usage` RPC over the existing immutable PostgreSQL ledger. `apps/core-api/operation_resources.py` and `workflow_worker.py` use it once after an uncertain acknowledgement. The RPC locks the same job, matches the original worker, fence and accounting values, and returns the prior receipt or uses the existing fenced writer for a missing one. Accounting recovery does not repeat the tool or knowledge query. Migration application and runtime acceptance pending.


## Unit 048 · distinguish current model authorization from prior graph revisions

Phases 13/20/21, AAI-07/08/09, S5-05/S7-01–S7-04. Migration `20261216000300_model_grant_revision_projection.sql` scopes the existing model authorization projection to the reviewed graph digest and distinguishes a changed revision, a revoked current grant and a current grant whose authorization window expired. `apps/core-api/graph_routing.py` translates those database facts into review states. Next.js, Python compatibility, Tauri, SwiftUI and Compose show the current revision and the shared explanation. Admission and authorization writes still use the existing exact grant and fence. Runtime acceptance and native distribution pending. Reserved Unit 030 audit producers remain unresolved.


## Unit 049 · reconcile registered local prompt token settlement

Phases 08/13/17/19/21, AAI-04/05/07/09, S5-05/S6-02/S6-04. `local_agent.py` checks actual token counts and bounded output before settling a local result. `local_run_worker.py` uses the new service-only `reconcile_local_prompt_settlement` RPC from migration `20261216000400_local_prompt_settlement_reconciliation.sql` after an uncertain acknowledgement. PostgreSQL checks the original lease, reservation fence, exact prompt, route, context profile and measured input before returning the committed usage or settling the same dispatched reservation through the existing writer. Inference is never repeated by accounting recovery. Runtime acceptance pending.


## Unit 050 · reconcile local objective checkpoints without repeating inference

Phases 08/13/17/21, AAI-04/05/07/09, S5-05/S6-04. `apps/core-api/local_run_worker.py` reconciles both normal checkpoint writes and already-authorized, pre-dispatch graph recovery through one fenced read of the existing local objective checkpoint. The coordinator advances only after confirming the exact successor version and snapshot. The original exception path applies if durable evidence is missing, mismatched or fenced out. The shared LangGraph scheduler still delegates execution and checkpoint persistence to the existing local controller. Runtime acceptance pending.


## Unit 051 · retain Gemini answers when PostgreSQL confirms an uncertain settlement

Phases 06/08/13/17/19/21, AAI-04/06/07/09, S5-05/S6-04. `apps/core-api/gemini_runtime.py` lets the existing fenced Gemini worker attempt to retain a complete in-envelope answer after a lost quota-settlement acknowledgement. The existing hold RPC atomically checks the actual matching token ledger, credential scope, ambiguous cost status, charge rows and current lease before retention. Independent verified zero-cost evidence is still required to release the answer. Provider dispatch and quota settlement are never repeated. Runtime acceptance pending.


## Unit 052 · retain private operator alert history across restarts

Phases 19/21, AAI-09, S8-03/S8-04. The private `ops_dashboard.py` optionally persists active issues and 64 bounded, identity-free alert transitions using an atomic file replacement. It restores retained alerts at startup, indicates storage availability through the existing authenticated dashboard and API, and applies a per-alert journal cooldown while allowing a higher severity to notify immediately. The Compose history overlay and the existing local Terraform operations profile accept a private operator-provisioned directory. Execution decisions still use PostgreSQL. Runtime acceptance and infrastructure activation pending.


## Unit 053 · carry cancellation across unchanged graph definitions

Phases 11/13/17/20/21, AAI-04/06/07/08/09, S5-05/S6-04. Migration `20261216000500_graph_cancellation_revision_continuity.sql` extends the existing PostgreSQL cancellation predicate so an independent accepted revision cannot reopen an unchanged cancelled node. A new definition still requires its own exact revision review and authorization. The shared graph projection, authorization, controller and workers reuse that predicate. `apps/core-api/graph_adaptation.py` excludes cancelled and erased attempts from automatic replacement. Runtime acceptance and migration application pending.


## Unit 054 · propose partial synthesis with retained evidence and viable compute

Phases 13/17/21, AAI-04/05/07/08/09, S5-05/S6-04. `apps/core-api/graph_adaptation.py` proposes partial synthesis only when work was actually omitted, independent productive nodes cannot still contribute, retained released evidence forms a closed subgraph and an available registered local placement fits the output and context envelope. A cancelled, unavailable or already-attempted final node is excluded. Exhaustion of the exact hosted objective token envelope may instead surface an independently reviewed local alternative. PostgreSQL still controls exact review, authorization and dispatch. Runtime acceptance pending. Attempted-synthesis successors remain reserved under Unit 029.


## Unit 055 · reconcile media checkpoint publication without running the generator again

Phases 13/16/17/21, AAI-04/06/07/09, S5-05/S5-07/S6-02/S6-03. The long-form, streaming PCM and video interval workers reuse existing fenced checkpoint reads after an uncertain publication acknowledgement. Only a matching published attempt, fence, digest, size, duration and confirmed release let the current lease continue. Malformed admission acknowledgements remain unresolved. The three workers preserve their existing chunk and interval attempt limits, source validation, publication accounting and process-release contract. Runtime acceptance pending.


## Unit 056 · honor terminal neural publication and uncertain training dispatch

Phases 05/16/17/19/21, AAI-06/07/09, S5-07/S6-01/S6-03. `neural_worker.py` uses the durable worker's committed outcome when PostgreSQL has already finalized publication. It no longer sends another finish that can obscure the original media receipt in operator metrics. `training_worker.py` treats lost or malformed dispatch acknowledgements as uncertain from the moment the fenced admission request starts, and checks the exact fence and digest shape on settlement. Existing supervisor receipts and confirmed process release remain authoritative. Runtime acceptance pending.


## Unit 057 · reconcile cross-engine worker duration receipts

Phases 05/11–14/16/17/19/21, AAI-04/06/07/09, S5-05/S5-08/S8-04. `apps/core-api/durable_worker.py` keeps the exact elapsed duration and lease identity stable after an uncertain acknowledgement. Service-only migration `20261216000600_job_resource_receipt_reconciliation.sql` adds a locked read of the existing attempt ledger. A matching immutable receipt can be confirmed after a newer fence, while a missing receipt must pass the original writer's current fencing and duration checks. Related execution, settlement and resource release decisions remain in their existing paths. Runtime acceptance pending.

## Unit 058 · emit graph governance audit events

Phases 04/11/13/19/20/21, AAI-06/07/08/09, S2-03/S5-02/S5-05/S5-08/S7-04. Migration `20261216000700_graph_governance_audit_events.sql` adds `private.record_graph_audit_event` and wraps the existing graph plan binding, pure-node authorization, model authorization, media authorization, revocation, node/branch cancellation, immutable revision acceptance and root resource limit configuration RPCs to emit content-free `graph.*` rows into `public.audit_events` only when state actually mutates (preserving idempotent replays without duplicate audit rows, existing row locks, RLS and reserved `20261215003000` identity). Activity category filters/hints across Next.js (`apps/web/src/components/app-shell/organization-activity.tsx`, `apps/web/src/app/app/activity/page.tsx`), Tauri (`native/desktop/src/workspace-audit-activity.ts`), SwiftUI (`native/apple/Sources/AuditActivity.swift`) and Compose (`native/android/app/src/main/java/com/thinkframe/mobile/AuditActivity.kt`) surface `graph` and the existing audit categories. Migration application and runtime acceptance pending. Reserved Unit 029 final-synthesis successor lineage remains open.

## Unit 059 · integrate restricted hybrid retrieval across all five surfaces

Phases 12/15/20/21, AAI-06/08/09, S5-04/S7-01–S7-04. Migration `20261216000800_hybrid_knowledge_search.sql` ranks existing full-text and local pgvector results in one caller-scoped PostgreSQL statement. It deduplicates the same document revision and chunk ordinal, preserves citation offsets and collection scope, and keeps the existing 20-result ceiling. The Python API reuses its authorized local query embedding. Next.js, Python compatibility, Tauri, SwiftUI and Android expose the explicit hybrid option with the existing semantic deadline across Go/gRPC and native transports. No hosted embedding or ingestion policy change. Runtime acceptance and migration application pending.


## Unit 060 · ground explicitly enabled local objectives in hybrid retrieval

Phases 08/12/13/15/17/21, AAI-03/04/06/08/09, S5-04/S5-05/S6-04. `apps/core-api/local_api.py` reuses the caller-scoped hybrid ranking from Unit 059 when a local chat or durable local objective explicitly requests documents. It keeps the four-passage bound, current collection and document-revision checks, exact tokenizer packing and durable source digest references. The existing local semantic profile and workspace entitlement still control availability. Runtime acceptance pending.

## Unit 061 · add immutable final-synthesis successor lineage

Phases 13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-01–S7-04. Migration `20261216000900_final_synthesis_successor_lineage.sql` adds `private.graph_final_node_id`, `private.graph_historical_final_node_ids` and `private.reviewable_graph_revision` so a settled failed or cancelled terminal synthesis node can receive a new immutable successor identity through `propose_graph_revision`/`accept_graph_revision` (retaining prior attempted definitions as immutable, never replacing released/active/unresolved final work, keeping reserved `20261215002900` untouched, and requiring renewed exact tokenizer review and authorization). Updates `private.graph_revision_activation_blockers`, `cancel_reviewed_graph_nodes` and the `review_route_graph` projection chain to expose `final_node_id` and support successor terminal nodes. `apps/core-api/graph_adaptation.py`, `graph_routing.py`, `hybrid_routes.py`, Tauri (`native/desktop/src/workspace.ts`), SwiftUI (`native/apple/Sources/ObjectiveRouting.swift`) and Compose (`native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`) propose, validate and respect successor terminal node identities. Migration application and runtime acceptance pending.

## Unit 062 · reconcile final-synthesis migration order and hybrid desktop search

Phases 12/13/15/20/21, AAI-06/08/09, S5-04/S5-05/S7-01. Moves the unapplied final-synthesis successor migration from `20261216000800` to `20261216000900_final_synthesis_successor_lineage.sql` so `20261216000800_hybrid_knowledge_search.sql` remains the sole `000800` migration, and restores the Unit 059 `hybrid` knowledge search option in `native/desktop/src/workspace.ts` alongside the `final_node_id` cancellation guard. Migration application and runtime acceptance pending.

## Unit 063 · audit committed graph admission and expose the compatibility filter

Phases 05/11/13/14/17/19/20/21, AAI-04/06/07/08/09, S5-02/S5-05/S5-08/S7-04. Migration `20261216001000_graph_admission_audit.sql` extends the existing audit producer from concurrent Unit 058. It records one event at commit for each new graph route leg, after its durable job, exact decision, grant and available reservations are bound. Idempotent reads of an existing admission do not insert another leg. The Python compatibility activity view adds a current workspace-admin Graph governance filter using existing API pagination. Runtime acceptance and migration application pending. Reserved Unit 030 source was not recovered.


## Unit 064 · require material recovery headroom for final-synthesis successors

Phases 13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-04. `graph_adaptation.py` keeps the final-synthesis successor policy from Unit 061 on the existing immutable revision path. Placement and model failures must have an independent registered alternative when required. A recorded local output-limit failure requires strictly more eligible output headroom within the original objective ledger and current registered context. Next.js and Python compatibility identify the current synthesis node from the shared projection and use exact node cancellation for it. Runtime acceptance pending.


## Unit 065 · audit graph outcomes and controller recovery observations

Phases 05/13/14/17/19/20/21, AAI-04/06/07/08/09, S5-05/S5-08/S7-04. Migration `20261216001100_graph_outcome_recovery_audit.sql` adds audit events in the transactions that change a graph job to a terminal or reconciliation state and append a durable controller recovery observation. Events retain the job or controller identity, available revision and review proofs, fence, state and bounded reason. A held Gemini answer is marked accounting-pending. The existing authorized enterprise activity feed consumes these graph events. No historical events are fabricated. Runtime acceptance and migration application pending.


## Unit 066 · audit objective-bound external-effect reconciliation

Phases 11/13/15/18/19/21, AAI-04/06/07/09, S5-02/S5-08/S8-04. Migration `20261216001200_external_effect_audit.sql` records existing objective-bound external-action requests, state changes and first verified receipt attachment in the workspace-admin audit feed. Events carry the approval and action binding, previous and current states, and receipt evidence without disclosing the receiver or payload. Existing separate review, dispatch, idempotency and receipt authorization remain authoritative. Runtime acceptance and migration application pending.


## Unit 067 · report output-limited final synthesis as partial

Phases 08/13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-04. Migration `20261216001300_graph_synthesis_output_limit.sql` classifies a released current local synthesis with a durable length finish as a partial objective. It preserves the released job and receipt and adds the exact reason to the shared graph snapshot. Next.js, Python compatibility, Tauri, SwiftUI and Compose display that reason. The existing attempt and release guards still govern any continuation. Runtime acceptance and migration application pending.

- `Unit 068`: Aligned Tauri, SwiftUI, Compose, Next.js and Python compatibility final-synthesis labels, adaptive-target labels and terminal cancel-branch exclusion (`final_node_id`).

- `Unit 069`: Added `supabase/migrations/20261216001400_gemini_hybrid_private_context.sql` and end-to-end `hybrid` Gemini private context retrieval across Core, Go gateway, gRPC, Rust/Tauri, Next.js, Python compatibility, SwiftUI and Compose.

- `Unit 070`: Added `native/desktop/src/workspace-delivery.ts` and wired Tauri desktop reviewed artifact delivery and external action controls in `native/desktop/src/workspace.ts`.

## Unit 071 · Independently reviewed synthesis continuation

AAI-03/04/06/08/09, S5-04/S7-01–04. Migration 20261216001500 and graph_adaptation.py, graph_routing.py and hybrid_routes.py bind the prior release and receipt to a targeted revision. Five graph clients display ordered releases and usage. Acceptance requires exact prior evidence, no inherited approval, a fresh measured local grant, separate fenced admission and preserved original receipts. Full prompt must fit 2,000 bytes. Migration application and runtime acceptance pending.

## Unit 072 · Check prior releases at the worker boundary

AAI-06/08/09, S5-04. Migration 20261216001600 projects ordered release hashes from the fenced grant read and audits synthesis dispatch, interruption and actual settlement transitions. graph_model_contracts.py rejects missing, reordered or changed parts before inference. Deploy worker and SQL together. Runtime acceptance pending.

## Unit 073 · Register settled synthesis releases and check deliverables

AAI-04/06/08/09, S5-04/S7-01–04. Migration 20261216001700 registers a content-free immutable manifest on the retained route decision at successful settled publication. graph_routing.py checks answer and manifest hashes. Five graph clients expose the digest and missing source IDs. For registered releases completion requires a stop, retained required nodes and source IDs across parts. Citation presence does not establish factual support. Runtime acceptance pending.

## Unit 074 · Private synthesis telemetry

Phase 21, AAI-08/09, S7-04. Migration 20261216001800 extends the bounded workflow observer. graph_observability.py and ops_dashboard.py distinguish unavailable coverage from zero, report limited releases, missing history, citation gaps, registered parts and pending continuation without exporting content. Upgrade observer before SQL. Runtime acceptance pending.

## Unit 075 · Reconcile ambiguous resource changes

AAI-08/09, S5-04/S7-04. Migration 20261216001900 and root_resources.py recover only a matching latest budget revision, actor, previous digest and exact limits through the offline_api.py allowlist. All clients retain the existing response. No second mutation. Complete detail sets require per-resource counts to agree. Runtime acceptance pending.

## Unit 076 · Preserve signed action receipts across connection loss

Phases 18/19/21, AAI-08/09, S5-04. artifact_dispatch.py uses migration 20261216002000 to resolve a verified receipt through a fresh restricted database connection after a transport error. Either the exact receipt already exists or the original sending claim is still current. No claim acquisition or HTTP replay during recovery. Offline reconciliation retained. Runtime acceptance pending.

## Unit 077 · Resolve knowledge publication acknowledgements

Phase 12, AAI-06/08/09, S5-04. Migration 20261216002100 wraps existing offline and attested vector publication with an atomic digest over the exact batch, evidence, revision and worker fence. knowledge_worker.py, offline_handlers.py and semantic_worker.py use a service-only receipt comparison on uncertainty. No repeated embedding or publication in recovery. Apply SQL before upgrading workers. Runtime acceptance pending.

## Unit 078 · Bind continuation lifecycle and recover missing grant acknowledgements

Phases 08/19/21, AAI-06/08/09. Migration 20261216002200 audits creation, pending approval and observed expiry without answer text. Deletion follows prior parts even if an original grant was already erased. hybrid_routes.py blocks missing history before measurement and resolves uncertain exact approvals by reading the bound grant without another authorization. Runtime acceptance pending.

## Unit 079 · Bind actual local budget and source lineage to model review

AAI-04/06/08/09, S5-04. Migration 20261216002300 signs the graph revision, configured local limits, current dual-ledger reservations and continuation receipts into the exact review. hybrid_routes.py reports available input/output and blocks over-budget decisions for every graph client. SQL before API. Runtime acceptance pending.

## Unit 080 · Recover final neural publication across media modes

Phase 16, AAI-07/08/09, S5-04. Migration 20261216002400 and neural_worker.py retain the original publication and process settlement routines. Terminal recovery sends no artifact bytes and requires the same worker, attempt, dispatch, contract and stored artifact hash. Missing proof remains uncertain. Apply SQL before worker rollout. Runtime acceptance pending.

- `Unit 081`: Added Gemini private-context source attribution across Next.js, Python compatibility, SwiftUI and Compose, plus Tauri and Python compatibility delivery receipt/history validation and display.

## Unit 082 · Read back exact billing and marketplace commands

Phases 18/19, AAI-08/09, S5-04. Migration 20261216002500 reads actor-scoped command hashes from billing and template events beyond the current page. billing.py and marketplace_governance.py use offline_api.py allowlisted reads after uncertain responses. Confirm the exact next revision and current authority without mutation replay, payment or execution grants. Runtime acceptance pending.

## Unit 083 · Confirm continuation plans across clients

AAI-03/04/06/09, S7-01–04. Five adaptation views show the source receipt and successor binding before consent. hybrid_routes.py resolves ambiguous acceptance only against the latest exact accepted proposal and graph history, preserving separate model authorization. No new migration. Runtime acceptance pending.

## Unit 084 · Distinguish declined continuation and fenced recovery

AAI-04/06/08/09, S7-01–04. All five clients label cancellation of an unapproved successor explicitly. Migration 20261216002600 records owner denial only before any grant or admission, and records pre-dispatch recovery only when the existing reservation history appends its recovery marker. No inferred denial from inactivity. Runtime acceptance pending.

## Unit 085 · Reconcile regenerated caption adoption

Phase 16, AAI-07/08/09. caption_regeneration.py and offline_api.py use migration 20261216002700 to resolve a lost adoption response against exact request, candidate, decision, parent hash and next revision. Current caption visibility and erasure rules remain authoritative. Runtime acceptance pending.

## Unit 086 · Recover exact private studio versions

Phases 10/13/15, AAI-08. library_api.py checks author, workspace, identity, next revision, private visibility, project, title and typed content for save responses across five studios, agent presets and workflow templates. Lost acknowledgements use the existing scoped history read, with no second save or publication. Runtime acceptance pending.

## Unit 087 · Admit structured tasks by their own measured prompts

AAI-02/03/04/05/08, Phases 08/10/13. local_agent.py bypasses unused planner byte estimates on new explicit deliverables, tries complete bounded evidence through exact measurement before shortening, and requests conflict reconciliation for multi-source synthesis. Existing checkpoint packing, role checks, delegation bounds, one-agent path and independent final reservations remain. Runtime acceptance pending.

- `Unit 088`: Added `native/desktop/src/workspace-gemini-context.ts` and wired Tauri desktop Gemini private-context preview/hybrid retrieval/consent controls in `native/desktop/src/workspace.ts`.

## Unit 090 — attempt-bound neural compute holds (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. Forward migration `supabase/migrations/20261216002900_neural_compute_holds.sql` adds private dispatch-bound holds for the registered primary CPU/GPU allocation, including each streaming, long-form and video checkpoint. Admission and new dispatch refuse unresolved holds; expired leases, interruption, reconciliation and job erasure do not release them. Existing successful publication transitions release only their matching hold; independently authenticated release evidence still requires implementation. Historical surviving unresolved attempts are backfilled, but erased history is not reconstructed. Delegated speech device accounting, operator release reconciliation, UI/metrics coverage and runtime acceptance remain outstanding. This is cooperative admission accounting, not hardware utilization. Unit 089 (`6afe4b1`) prepared `20261216002800_neural_publication_boundary.sql` and tightened `apps/core-api/neural_worker.py` dispatch acknowledgements. Both original 66000 migrations and reserved 15000100 are untouched; reserved continuations 029/030 were delivered under 20261216000900 and 20261216000700 respectively, not recreated. No validation, migration replay, activation or deployment was performed.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

| Unit | Remote SHA | Scope |
| --- | --- | --- |
| 093 | `a4781a0ed2c10c39ec0a8c8fd6fc447233d8de7d` | Checkpoint receipts and publication fencing |
| 094 | `e8b432afd33acc360b56b4841cedfbb9e94e3711` | Independent delegated speech receipts and retained CPU allocations |
| 095 | `01fb030d9f5fc0be91afe6f88441bb0a10178b91` | Restricted release reconciliation and receipt recovery |
| 096 | `fc8f55e607155a6865698dc2a4efa8cc9037fd45` | Shared private execution projections and worker pressure |
| 097 | `2dd676d62b20b55027f78753eb0ee2f0371da6ab` | Five application surfaces and maintenance mounts |
| 098 | `0ea1f1a7011266cda358ca8dd034aa45e0ec6e53` | Restore complete Python source after connector truncation |
| 099 | `e86ea19e877218f406ac5c8181c33271d53dd269` | Fresh standalone replacement authorization and five-client review controls |
| 100 | `2bb9456a93a745cc4d5d12001e3e65bcd7613d56` | Termination intent and erased execution history |

Unit 101 owns this documentation checkpoint. Exact changed filenames and next resume are in the single linked checklist.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 implementation records

The authoritative Batch 02 continuation records exact source files and confirmed commits. Core owner planning lives in `apps/core-api/objective_intake.py`, `apps/core-api/objective_assessment.py` and `apps/core-api/objective_planning.py`. Existing local agent and worker files execute and account for approved text teams. Retained intake and reviewed local admission use forward migrations 05500–06500.

[Batch 02 checklist and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

The linked file contains exact source paths, immutable delivery SHAs, migration order, unresolved criteria and the next resume point. Preserve all five client implementations.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

The linked inventory records exact changed paths, migration order, functional SHAs and next source dependencies.

[AAI-02 and AAI-03 evidence](BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.

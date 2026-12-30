FROM python:3.13-slim
WORKDIR /app
# Local Unicode PDF export. Pango shapes complex scripts with embedded Noto subsets.
RUN apt-get update && apt-get install -y --no-install-recommends libpangocairo-1.0-0 fonts-noto-core fontconfig \
    && fc-cache -f && rm -rf /var/lib/apt/lists/*
COPY requirements.txt requirements-agent-sdk.txt requirements-redis.txt requirements-langgraph.txt ./
ARG INCLUDE_LANGGRAPH=false
ARG INCLUDE_REDIS=false
ARG INCLUDE_AGENT_SDK=false
# Resolve selected optional integrations against the same pinned Core dependencies.
RUN --mount=type=secret,id=build_ca,target=/etc/ssl/certs/ca-certificates.crt \
    set -eu; set -- -r requirements.txt; \
    if [ "$INCLUDE_AGENT_SDK" = "true" ]; then set -- "$@" -r requirements-agent-sdk.txt; fi; \
    if [ "$INCLUDE_REDIS" = "true" ]; then set -- "$@" -r requirements-redis.txt; fi; \
    if [ "$INCLUDE_LANGGRAPH" = "true" ]; then set -- "$@" -r requirements-langgraph.txt; fi; \
    python -m pip install --no-cache-dir "$@" && python -m pip check
COPY --chmod=0444 worker_observability.py ops_dashboard.py worker_secret.py speech_worker.py neural_media.py neural_worker.py private_media.py media_storage.py media_render_contracts.py run_events.py main.py runtime_metrics.py mutations.py workspaces.py provider_catalog.py catalog_support.py catalog_routes.py openrouter_catalog.py gemini_catalog.py provider_contracts.py provider_gateway.py provider_stream.py execution_policy.py model_hub.py dashboard.py provider_retry.py provider_routing.py provider_health.py provider_health_store.py provider_runtime.py deepseek_catalog.py catalog_vault.py organization_activity.py usage.py billing.py billing_contracts.py workspace_entitlements.py capability_policy.py model_hub_api.py durable_worker.py redis_coordination.py tool_registry.py tool_api.py approval_api.py public_citation.py orcid_profile.py github_profile.py github_sync.py connector_registry.py connector_contracts.py knowledge_lifecycle.py knowledge_lifecycle_contracts.py model_training.py training_contracts.py training_worker.py library_api.py project_dependency_contracts.py marketplace_governance.py artifact_dispatch.py workflow_api.py workflow_schedule_api.py workflow_runtime.py workflow_worker.py local_registry.py local_inference.py local_token_stream.py local_tasks.py local_api.py hybrid_routes.py graph_routing.py graph_media_authorization.py graph_model_contracts.py graph_adaptation.py graph_observability.py caption_revisions.py caption_regeneration.py longform_pcm.py longform_media.py longform_worker.py streaming_pcm.py streaming_caption_media.py streaming_caption_worker.py video_interval_contracts.py video_interval_media.py video_interval_worker.py root_resources.py operation_resources.py local_run_contracts.py local_prompt_accounting.py knowledge_index_review.py local_run_api.py local_run_worker.py specialist_worker.py objective_assessment.py objective_intake.py objective_studio.py objective_planning.py objective_range_budget.py local_agent.py offline_api.py offline_contracts.py offline_handlers.py model_comparison.py knowledge_ingestion.py knowledge_api.py knowledge_worker.py semantic_embeddings.py semantic_worker.py agent_plan.py agent_engine.py agent_graph.py agent_sdk.py agent_runtime.py agent_api.py runtime_vault.py gemini_runtime.py gemini_live_worker.py gemini_chat_contracts.py gemini_chat_api.py gemini_agent.py gemini_objective.py gemini_context.py knowledge_context.py gemini_chat_worker.py gemini_byok.py account_data.py invitation_service.py ./
COPY --chmod=0444 residency_worker.py aai_capacity.py aai_comparison.py aai_execution.py aai_pipeline.py aai_worker.py agent_team.py audio_intelligence.py autonomous_executor.py autonomous_executor_integrations.py compute_optimizer.py context_engineering.py data_analysis.py document_intelligence.py studio_documents.py unicode_pdf.py external_action_receiver.py gguf_metadata.py hardware_observability.py hf_models.py image_intelligence.py mcp_tools.py memory_system.py model_router.py neural_receipt_recovery.py semantic_compute.py semantic_process.py video_intelligence.py workflow_scheduler.py ./
COPY --chmod=0444 explicit_consent.py caller_identity.py execution_json.py workflow_evidence.py text_evidence.py aai_deliverables.py objective_activity.py objective_candidates.py objective_tools.py objective_usage.py semantic_artifacts.py ./
COPY --chmod=0444 admin_control_api.py admin_ssrf.py admin_downloads.py admin_merge.py chat_copies.py provider_budget.py provider_policy_api.py provider_execution.py ./
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 65532:65532
EXPOSE 8000
CMD ["python", "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log", "--no-proxy-headers"]

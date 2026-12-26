-- Forward-only RPC grant repair (Mission v12.0).
-- The trusted AAI worker calls the executor/AAI public RPC wrappers with a
-- service-role JWT; those wrappers were granted only to authenticated, so the
-- worker could not reach them. The private impls already gate on
-- auth.role()='service_role', so granting the wrappers to service_role adds no
-- privilege bypass. Separately, the owner-facing execution-request wrappers
-- (invoker) call auth.uid()-scoped private impls that were granted only to
-- service_role; the calling owner needs impl EXECUTE for the internal call to
-- resolve. No schema, RLS, ownership or contract change; grants only.
begin;

-- Worker-invoked AAI/executor wrappers: add service_role execute.
-- 14200 capability-policy
grant execute on function public.validate_dependency_graph(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_steps jsonb) to service_role;
grant execute on function public.evaluate_capability_eligibility(p_id uuid, p_workspace uuid, p_actor uuid, p_capability_name text) to service_role;
grant execute on function public.check_runtime_compatibility(p_id uuid, p_workspace uuid, p_actor uuid, p_plan jsonb) to service_role;
grant execute on function public.check_resource_aware_discovery(p_id uuid, p_workspace uuid, p_actor uuid, p_capabilities jsonb) to service_role;
grant execute on function public.check_permission_aware_discovery(p_id uuid, p_workspace uuid, p_actor uuid, p_capabilities jsonb) to service_role;
grant execute on function public.validate_dependency_graph_policy(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_steps jsonb) to service_role;

-- 14300 AAI plan persistence
grant execute on function public.record_intent_assessment(p_id uuid, p_workspace uuid, p_actor uuid, p_objective_id uuid, p_complexity text, p_required_capabilities text[], p_estimated_steps integer, p_estimated_tokens integer, p_estimated_vram_mb integer, p_confidence double precision, p_reasoning text) to service_role;
grant execute on function public.record_structured_plan(p_id uuid, p_workspace uuid, p_actor uuid, p_objective_id uuid, p_plan_id uuid, p_steps jsonb, p_dependencies jsonb, p_total_estimated_tokens integer, p_total_estimated_vram_mb integer, p_status text, p_intent_complexity text, p_intent_required_capabilities text[], p_intent_estimated_steps integer, p_intent_estimated_tokens integer, p_intent_estimated_vram_mb integer, p_intent_confidence double precision, p_intent_reasoning text) to service_role;
grant execute on function public.record_plan_revision(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_revision_number integer, p_steps jsonb, p_dependencies jsonb, p_changed_by text, p_change_reason text) to service_role;
grant execute on function public.record_agent_identity(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_agent_id text, p_role text, p_capabilities text[], p_assigned_steps text[], p_budget_tokens integer, p_budget_vram_mb integer) to service_role;
grant execute on function public.record_dependency_graph(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_nodes jsonb, p_edges jsonb, p_topological_order text[]) to service_role;
grant execute on function public.record_root_budget(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_budget_id uuid, p_total_tokens integer, p_total_vram_mb integer, p_allocated_tokens integer, p_allocated_vram_mb integer, p_shared_reserve_tokens integer, p_shared_reserve_vram_mb integer) to service_role;
grant execute on function public.record_plan_validation(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_valid boolean, p_errors jsonb, p_warnings jsonb) to service_role;

-- 14400 AAI execution artifacts
grant execute on function public.record_execution_step(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_step_id text, p_agent_id text, p_capability text, p_arguments jsonb, p_status text, p_started_at timestamptz, p_completed_at timestamptz, p_result jsonb, p_error text, p_tokens_used integer, p_vram_used_mb integer, p_execution_time_ms integer, p_retry_count integer) to service_role;
grant execute on function public.record_delegation(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_delegation_id text, p_parent_step_id text, p_child_steps text[], p_delegation_type text, p_condition text, p_status text) to service_role;
grant execute on function public.record_fan_in_result(p_id uuid, p_workspace uuid, p_actor uuid, p_delegation_id uuid, p_child_results jsonb, p_aggregated_result jsonb, p_success boolean) to service_role;
grant execute on function public.record_replan_trigger(p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_trigger_type text, p_failed_step_id text, p_reason text, p_context jsonb) to service_role;
grant execute on function public.record_execution_fence(p_id uuid, p_workspace uuid, p_actor uuid, p_resource_id text, p_execution_id uuid, p_timeout_seconds integer) to service_role;
grant execute on function public.release_execution_fence(p_id uuid, p_workspace uuid, p_actor uuid, p_resource_id text, p_execution_id uuid) to service_role;
grant execute on function public.record_redis_dispatch(p_id uuid, p_workspace uuid, p_actor uuid, p_queue_name text, p_channel_name text, p_task_payload jsonb, p_status text) to service_role;
grant execute on function public.record_tool_execution(p_id uuid, p_workspace uuid, p_actor uuid, p_step_id uuid, p_tool_name text, p_arguments jsonb, p_approval_id uuid, p_approval_status text, p_approval_reason text, p_result jsonb, p_error text, p_executed_at timestamptz) to service_role;
grant execute on function public.record_knowledge_operation(p_id uuid, p_workspace uuid, p_actor uuid, p_operation text, p_scope text, p_query text, p_content text, p_result jsonb) to service_role;

-- User-invoked execution-request impls (14700): add authenticated execute.
-- These impls derive the actor from auth.uid(); the owner-facing invoker
-- wrappers call them internally, so the owner needs impl EXECUTE.
grant execute on function private.submit_aai_execution_request_impl(p_id uuid, p_workspace uuid, p_objective_id uuid, p_config jsonb) to authenticated;
grant execute on function private.read_aai_execution_requests_impl(p_workspace uuid, p_id uuid, p_limit integer) to authenticated;
grant execute on function private.cancel_aai_execution_request_impl(p_workspace uuid, p_id uuid) to authenticated;

commit;

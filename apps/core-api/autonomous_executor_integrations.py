"""RPC/FastAPI integrations for autonomous executor.

Provides concrete implementations for the RPC/FastAPI integrations that
the autonomous executor needs but are currently only documented.
These functions use the Supabase client to call RPCs and FastAPI routes.
"""
import asyncio
from hashlib import sha256
from typing import Any, Optional
from uuid import UUID, uuid4

import httpx

from execution_json import decode_execution_json


# ============================================================================
# Objective Planning Integrations (via Supabase RPC)
# ============================================================================

async def rpc_inspect_sources(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    sources: list[dict],
    root: str,
    version: int,
) -> dict:
    """Call inspect_sources RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
        "sources": sources,
        "root": root,
        "version": version,
    }
    response = await client.post(
        "/rest/v1/rpc/inspect_sources",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_knowledge_prompt(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    root: str,
    version: int,
    prompt: str,
) -> dict:
    """Call knowledge_prompt RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "root": root,
        "version": version,
        "prompt": prompt,
    }
    response = await client.post(
        "/rest/v1/rpc/knowledge_prompt",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_specialist_capacity(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call specialist_capacity RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/specialist_capacity",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_require_hosted_assignments(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    plan: dict,
) -> dict:
    """Call require_hosted_assignments RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
        "plan": plan,
    }
    response = await client.post(
        "/rest/v1/rpc/require_hosted_assignments",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_supporting_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    intake: dict,
    plan: dict,
    workflow: dict,
    agents: dict,
) -> dict:
    """Call supporting_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
        "intake": intake,
        "plan": plan,
        "workflow": workflow,
        "agents": agents,
    }
    response = await client.post(
        "/rest/v1/rpc/supporting_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_record_plan_feasibility(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    objective_id: str,
    intake_version: int,
    plan_digest: str,
    feasible: bool,
    blocking_reasons: list[str],
    type_compatibility: dict,
) -> dict:
    """Call record_plan_feasibility RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "objective_id": objective_id,
        "intake_version": intake_version,
        "plan_digest": plan_digest,
        "feasible": feasible,
        "blocking_reasons": blocking_reasons,
        "type_compatibility": type_compatibility,
    }
    response = await client.post(
        "/rest/v1/rpc/record_plan_feasibility",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_record_specialist_isolation(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    objective_id: str,
    intake_version: int,
    isolated: bool,
    boundary_violations: list[str],
    shared_context_nodes: list[str],
) -> dict:
    """Call record_specialist_isolation RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "objective_id": objective_id,
        "intake_version": intake_version,
        "isolated": isolated,
        "boundary_violations": boundary_violations,
        "shared_context_nodes": shared_context_nodes,
    }
    response = await client.post(
        "/rest/v1/rpc/record_specialist_isolation",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_replan_on_validation_failure(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    plan: dict,
    failed_validation: dict,
) -> dict:
    """Call replan_on_validation_failure RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "plan": plan,
        "failed_validation": failed_validation,
    }
    response = await client.post(
        "/rest/v1/rpc/replan_on_validation_failure",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_handle_dependency_cancellation(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    objective_id: str,
    intake_version: int,
    cancelled_task_id: str,
    plan: dict,
) -> dict:
    """Call handle_dependency_cancellation RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "objective_id": objective_id,
        "intake_version": intake_version,
        "cancelled_task_id": cancelled_task_id,
        "plan": plan,
    }
    response = await client.post(
        "/rest/v1/rpc/handle_dependency_cancellation",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_handle_dependency_recovery(
    client: httpx.AsyncClient,
    headers: dict,
    actor: UUID,
    workspace: UUID,
    objective_id: str,
    intake_version: int,
    recovered_task_id: str,
    plan: dict,
) -> dict:
    """Call handle_dependency_recovery RPC via Supabase."""
    payload = {
        "actor": str(actor),
        "workspace": str(workspace),
        "objective_id": objective_id,
        "intake_version": intake_version,
        "recovered_task_id": recovered_task_id,
        "plan": plan,
    }
    response = await client.post(
        "/rest/v1/rpc/handle_dependency_recovery",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_validate_dependency_graph(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    plan_steps: list[dict],
) -> dict:
    """Call validate_dependency_graph RPC via Supabase.

    The public wrapper signature is
    ``validate_dependency_graph(p_id uuid, p_workspace uuid, p_actor uuid,
    p_plan_steps jsonb)``; ``p_id`` binds the validation operation identity.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_steps": plan_steps,
    }
    response = await client.post(
        "/rest/v1/rpc/validate_dependency_graph",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_evaluate_capability_eligibility(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    capability_name: str,
) -> dict:
    """Call evaluate_capability_eligibility RPC via Supabase.

    Public wrapper: ``evaluate_capability_eligibility(p_id uuid, p_workspace
    uuid, p_actor uuid, p_capability_name text)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_capability_name": capability_name,
    }
    response = await client.post(
        "/rest/v1/rpc/evaluate_capability_eligibility",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_check_runtime_compatibility(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    plan: dict,
) -> dict:
    """Call check_runtime_compatibility RPC via Supabase.

    Public wrapper: ``check_runtime_compatibility(p_id uuid, p_workspace uuid,
    p_actor uuid, p_plan jsonb)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan": plan,
    }
    response = await client.post(
        "/rest/v1/rpc/check_runtime_compatibility",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_check_resource_aware_discovery(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    capabilities: list[dict],
) -> dict:
    """Call check_resource_aware_discovery RPC via Supabase.

    Public wrapper: ``check_resource_aware_discovery(p_id uuid, p_workspace
    uuid, p_actor uuid, p_capabilities jsonb)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_capabilities": capabilities,
    }
    response = await client.post(
        "/rest/v1/rpc/check_resource_aware_discovery",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_check_permission_aware_discovery(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    capabilities: list[dict],
) -> dict:
    """Call check_permission_aware_discovery RPC via Supabase.

    Public wrapper: ``check_permission_aware_discovery(p_id uuid, p_workspace
    uuid, p_actor uuid, p_capabilities jsonb)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_capabilities": capabilities,
    }
    response = await client.post(
        "/rest/v1/rpc/check_permission_aware_discovery",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


# ============================================================================
# AAI execution persistence (via Supabase RPC)
# ============================================================================

async def rpc_record_replan_trigger(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    plan_id: str | None,
    trigger_type: str,
    failed_step_id: str | None,
    reason: str,
    context: dict,
) -> dict:
    """Call record_replan_trigger RPC via Supabase (AAI-07).

    Public wrapper: ``record_replan_trigger(p_id uuid, p_workspace uuid,
    p_actor uuid, p_plan_id uuid, p_trigger_type text, p_failed_step_id text,
    p_reason text, p_context jsonb)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": plan_id,
        "p_trigger_type": trigger_type,
        "p_failed_step_id": failed_step_id,
        "p_reason": reason,
        "p_context": context,
    }
    response = await client.post(
        "/rest/v1/rpc/record_replan_trigger",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_record_plan_revision(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    plan_id: str,
    revision_number: int,
    steps: list,
    dependencies: dict,
    changed_by: str,
    change_reason: str,
) -> dict:
    """Call record_plan_revision RPC via Supabase (AAI-04).

    Public wrapper: ``record_plan_revision(p_id uuid, p_workspace uuid,
    p_actor uuid, p_plan_id uuid, p_revision_number integer, p_steps jsonb,
    p_dependencies jsonb, p_changed_by text, p_change_reason text)``.
    """
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": plan_id,
        "p_revision_number": revision_number,
        "p_steps": steps,
        "p_dependencies": dependencies,
        "p_changed_by": changed_by,
        "p_change_reason": change_reason,
    }
    response = await client.post(
        "/rest/v1/rpc/record_plan_revision",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def _post_rpc(client: httpx.AsyncClient, headers: dict, name: str, payload: dict) -> dict:
    """POST an RPC payload and return the decoded JSON response."""
    response = await client.post("/rest/v1/rpc/" + name, headers=headers, json=payload)
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_record_intent_assessment(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    objective_id: str, complexity: str, required_capabilities: list,
    estimated_steps: int, estimated_tokens: int, estimated_vram_mb: int,
    confidence: float, reasoning: str,
) -> dict:
    """record_intent_assessment(p_id, p_workspace, p_actor, p_objective_id,
    p_complexity, p_required_capabilities, p_estimated_steps,
    p_estimated_tokens, p_estimated_vram_mb, p_confidence, p_reasoning)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_objective_id": str(objective_id),
        "p_complexity": complexity,
        "p_required_capabilities": required_capabilities,
        "p_estimated_steps": estimated_steps,
        "p_estimated_tokens": estimated_tokens,
        "p_estimated_vram_mb": estimated_vram_mb,
        "p_confidence": confidence,
        "p_reasoning": reasoning,
    }
    return await _post_rpc(client, headers, "record_intent_assessment", payload)


async def rpc_record_structured_plan(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    objective_id: str, plan_id: str, steps: list, dependencies: dict,
    total_estimated_tokens: int, total_estimated_vram_mb: int, status: str,
    intent: dict | None,
) -> dict:
    """record_structured_plan(...) - the plan plus its originating intent."""
    intent = intent or {}
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_objective_id": str(objective_id),
        "p_plan_id": str(plan_id),
        "p_steps": steps,
        "p_dependencies": dependencies,
        "p_total_estimated_tokens": total_estimated_tokens,
        "p_total_estimated_vram_mb": total_estimated_vram_mb,
        "p_status": status,
        "p_intent_complexity": intent.get("complexity"),
        "p_intent_required_capabilities": intent.get("required_capabilities") or [],
        "p_intent_estimated_steps": intent.get("estimated_steps"),
        "p_intent_estimated_tokens": intent.get("estimated_tokens"),
        "p_intent_estimated_vram_mb": intent.get("estimated_vram_mb"),
        "p_intent_confidence": intent.get("confidence"),
        "p_intent_reasoning": intent.get("reasoning"),
    }
    return await _post_rpc(client, headers, "record_structured_plan", payload)


async def rpc_record_agent_identity(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, agent_id: str, role: str, capabilities: list,
    assigned_steps: list, budget_tokens: int, budget_vram_mb: int,
) -> dict:
    """record_agent_identity(p_id, p_workspace, p_actor, p_plan_id, p_agent_id,
    p_role, p_capabilities, p_assigned_steps, p_budget_tokens, p_budget_vram_mb)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_agent_id": agent_id,
        "p_role": role,
        "p_capabilities": capabilities,
        "p_assigned_steps": assigned_steps,
        "p_budget_tokens": budget_tokens,
        "p_budget_vram_mb": budget_vram_mb,
    }
    return await _post_rpc(client, headers, "record_agent_identity", payload)


async def rpc_record_dependency_graph(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, nodes: dict, edges: list, topological_order: list,
) -> dict:
    """record_dependency_graph(p_id, p_workspace, p_actor, p_plan_id, p_nodes,
    p_edges, p_topological_order)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_nodes": nodes,
        "p_edges": edges,
        "p_topological_order": topological_order,
    }
    return await _post_rpc(client, headers, "record_dependency_graph", payload)


async def rpc_record_root_budget(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, budget_id: str, total_tokens: int, total_vram_mb: int,
    allocated_tokens: int, allocated_vram_mb: int,
    shared_reserve_tokens: int, shared_reserve_vram_mb: int,
) -> dict:
    """record_root_budget(p_id, p_workspace, p_actor, p_plan_id, p_budget_id,
    p_total_tokens, p_total_vram_mb, p_allocated_tokens, p_allocated_vram_mb,
    p_shared_reserve_tokens, p_shared_reserve_vram_mb)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_budget_id": str(budget_id),
        "p_total_tokens": total_tokens,
        "p_total_vram_mb": total_vram_mb,
        "p_allocated_tokens": allocated_tokens,
        "p_allocated_vram_mb": allocated_vram_mb,
        "p_shared_reserve_tokens": shared_reserve_tokens,
        "p_shared_reserve_vram_mb": shared_reserve_vram_mb,
    }
    return await _post_rpc(client, headers, "record_root_budget", payload)


async def rpc_record_plan_validation(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, valid: bool, errors: list, warnings: list,
) -> dict:
    """record_plan_validation(p_id, p_workspace, p_actor, p_plan_id, p_valid,
    p_errors, p_warnings)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_valid": valid,
        "p_errors": errors,
        "p_warnings": warnings,
    }
    return await _post_rpc(client, headers, "record_plan_validation", payload)


async def rpc_record_execution_fence(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    resource_id: str, execution_id: str, timeout_seconds: int,
) -> dict:
    """record_execution_fence(p_id, p_workspace, p_actor, p_resource_id,
    p_execution_id, p_timeout_seconds)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_resource_id": resource_id,
        "p_execution_id": str(execution_id),
        "p_timeout_seconds": timeout_seconds,
    }
    return await _post_rpc(client, headers, "record_execution_fence", payload)


async def rpc_release_execution_fence(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    resource_id: str, execution_id: str,
) -> dict:
    """release_execution_fence(p_id, p_workspace, p_actor, p_resource_id,
    p_execution_id)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_resource_id": resource_id,
        "p_execution_id": str(execution_id),
    }
    return await _post_rpc(client, headers, "release_execution_fence", payload)


async def rpc_record_execution_step(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, step_id: str, agent_id: str, capability: str, arguments: dict,
    status: str, started_at: str | None, completed_at: str | None,
    result: dict | None, error: str | None, tokens_used: int, vram_used_mb: int,
    execution_time_ms: int, retry_count: int,
) -> dict:
    """record_execution_step(p_id, p_workspace, p_actor, p_plan_id, p_step_id,
    p_agent_id, p_capability, p_arguments, p_status, p_started_at,
    p_completed_at, p_result, p_error, p_tokens_used, p_vram_used_mb,
    p_execution_time_ms, p_retry_count). Durable per-step execution record."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_step_id": step_id,
        "p_agent_id": agent_id,
        "p_capability": capability,
        "p_arguments": arguments,
        "p_status": status,
        "p_started_at": started_at,
        "p_completed_at": completed_at,
        "p_result": result,
        "p_error": error,
        "p_tokens_used": tokens_used,
        "p_vram_used_mb": vram_used_mb,
        "p_execution_time_ms": execution_time_ms,
        "p_retry_count": retry_count,
    }
    return await _post_rpc(client, headers, "record_execution_step", payload)


async def rpc_record_delegation(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, delegation_id: str, parent_step_id: str, child_steps: list,
    delegation_type: str, condition: str | None, status: str,
) -> dict:
    """record_delegation(p_id, p_workspace, p_actor, p_plan_id, p_delegation_id,
    p_parent_step_id, p_child_steps, p_delegation_type, p_condition,
    p_status)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_delegation_id": delegation_id,
        "p_parent_step_id": parent_step_id,
        "p_child_steps": child_steps,
        "p_delegation_type": delegation_type,
        "p_condition": condition,
        "p_status": status,
    }
    return await _post_rpc(client, headers, "record_delegation", payload)


async def rpc_record_fan_in_result(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    delegation_id: str, child_results: list, aggregated_result: dict | None,
    success: bool,
) -> dict:
    """record_fan_in_result(p_id, p_workspace, p_actor, p_delegation_id,
    p_child_results, p_aggregated_result, p_success)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_delegation_id": str(delegation_id),
        "p_child_results": child_results,
        "p_aggregated_result": aggregated_result,
        "p_success": success,
    }
    return await _post_rpc(client, headers, "record_fan_in_result", payload)


async def rpc_record_tool_execution(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    step_id: str, tool_name: str, arguments: dict, approval_id: str | None,
    approval_status: str | None, approval_reason: str | None,
    result: dict | None, error: str | None, executed_at: str | None,
) -> dict:
    """record_tool_execution(p_id, p_workspace, p_actor, p_step_id, p_tool_name,
    p_arguments, p_approval_id, p_approval_status, p_approval_reason, p_result,
    p_error, p_executed_at)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_step_id": str(step_id),
        "p_tool_name": tool_name,
        "p_arguments": arguments,
        "p_approval_id": str(approval_id) if approval_id else None,
        "p_approval_status": approval_status,
        "p_approval_reason": approval_reason,
        "p_result": result,
        "p_error": error,
        "p_executed_at": executed_at,
    }
    return await _post_rpc(client, headers, "record_tool_execution", payload)


async def rpc_record_knowledge_operation(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    operation: str, scope: str, query: str | None, content: str | None,
    result: dict | None,
) -> dict:
    """record_knowledge_operation(p_id, p_workspace, p_actor, p_operation,
    p_scope, p_query, p_content, p_result)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_operation": operation,
        "p_scope": scope,
        "p_query": query,
        "p_content": content,
        "p_result": result,
    }
    return await _post_rpc(client, headers, "record_knowledge_operation", payload)


async def rpc_record_redis_dispatch(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    queue_name: str, channel_name: str | None, task_payload: dict, status: str,
) -> dict:
    """record_redis_dispatch(p_id, p_workspace, p_actor, p_queue_name,
    p_channel_name, p_task_payload, p_status)."""
    payload = {
        "p_id": str(uuid4()),
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_queue_name": queue_name,
        "p_channel_name": channel_name,
        "p_task_payload": task_payload,
        "p_status": status,
    }
    return await _post_rpc(client, headers, "record_redis_dispatch", payload)


async def rpc_record_deliverable_artifact(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID,
    plan_id: str, objective_id: str, deliverable_id: str | None, step_id: str | None,
    artifact_kind: str, title: str, content: dict | None, version: int,
    storage_ref: str | None, provenance: dict,
) -> dict:
    """record_deliverable_artifact(p_workspace, p_actor, p_plan_id,
    p_objective_id, p_deliverable_id, p_step_id, p_artifact_kind, p_title,
    p_content, p_version, p_storage_ref, p_provenance). Worker-side durable
    artifact recording (service_role)."""
    payload = {
        "p_workspace": str(workspace),
        "p_actor": str(actor),
        "p_plan_id": str(plan_id),
        "p_objective_id": str(objective_id),
        "p_deliverable_id": deliverable_id,
        "p_step_id": step_id,
        "p_artifact_kind": artifact_kind,
        "p_title": title,
        "p_content": content,
        "p_version": version,
        "p_storage_ref": storage_ref,
        "p_provenance": provenance,
    }
    return await _post_rpc(client, headers, "record_deliverable_artifact", payload)


async def rpc_publish_deliverable_artifact(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, artifact_id: str,
) -> dict:
    """publish_deliverable_artifact(p_workspace, p_artifact_id). Owner-authorized
    publication with an immutable receipt; the actor derives from the
    authenticated context inside the RPC."""
    payload = {
        "p_workspace": str(workspace),
        "p_artifact_id": str(artifact_id),
    }
    return await _post_rpc(client, headers, "publish_deliverable_artifact", payload)


async def rpc_read_deliverable_artifacts(
    client: httpx.AsyncClient, headers: dict, workspace: UUID, objective_id: str,
    limit: int | None,
) -> dict:
    """read_deliverable_artifacts(p_workspace, p_objective_id, p_limit).
    Owner-scoped artifact read."""
    payload = {
        "p_workspace": str(workspace),
        "p_objective_id": str(objective_id),
        "p_limit": limit,
    }
    return await _post_rpc(client, headers, "read_deliverable_artifacts", payload)


# ============================================================================
# Approval API Integrations (via FastAPI routes)
# ============================================================================

async def http_request_tool_approval(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    tool_name: str,
    arguments: dict,
) -> dict:
    """Request tool approval via FastAPI route."""
    payload = {
        "workspace_id": str(workspace),
        "id": str(uuid4()),
        "operation": "request_tool",
        "tool_name": tool_name,
        "tool_input": arguments["input"],
        "payload_digest": sha256(arguments["input"].encode()).hexdigest(),
        "title": f"Execute {tool_name}",
    }
    response = await client.post(
        "/v1/approvals",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def http_change_tool_approval(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    approval_id: UUID,
    action: str,  # "approve_tool", "reject_tool", "revoke_tool"
    payload_digest: str,
) -> dict:
    """Change tool approval via FastAPI route."""
    payload = {
        "operation": action,
        "workspace_id": str(workspace),
        "id": str(approval_id),
        "payload_digest": payload_digest,
    }
    response = await client.post(
        "/v1/approvals",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def http_list_approvals(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
) -> list[dict]:
    """List approvals via FastAPI route."""
    response = await client.post(
        "/v1/approvals",
        headers=headers,
        json={"operation": "list_tools", "workspace_id": str(workspace)},
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


# ============================================================================
# Capability Policy Integrations (via Supabase RPC)
# ============================================================================

async def rpc_discover_connector_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_connector_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_connector_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_discover_provider_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_provider_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_provider_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_discover_local_model_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_local_model_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_local_model_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_discover_mcp_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_mcp_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_mcp_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_discover_tool_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_tool_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_tool_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def rpc_discover_worker_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> dict:
    """Call discover_worker_capabilities RPC via Supabase."""
    payload = {
        "workspace": str(workspace),
        "actor": str(actor),
    }
    response = await client.post(
        "/rest/v1/rpc/discover_worker_capabilities",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


# ============================================================================
# Tool API Integrations (via FastAPI routes)
# ============================================================================

async def http_execute_tool(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    tool_name: str,
    arguments: dict,
) -> dict:
    """Execute tool via FastAPI route."""
    payload = {
        "workspace_id": str(workspace), "name": tool_name,
        "invocation_id": str(arguments.get("approval_id") or uuid4()),
        "input": arguments["input"],
        "payload_digest": sha256(arguments["input"].encode()).hexdigest(),
    }
    response = await client.post(
        "/v1/tools/execute",
        headers=headers,
        json=payload,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


async def http_list_tool_capabilities(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> list[dict]:
    """List tool capabilities via FastAPI route."""
    response = await client.get(
        f"/v1/workspaces/{workspace}/tools/capabilities",
        headers=headers,
    )
    response.raise_for_status()
    return decode_execution_json(response.content)


# ============================================================================
# High-level orchestration functions for autonomous executor
# ============================================================================

class ExecutorIntegrations:
    """High-level integration wrapper for autonomous executor."""

    def __init__(self, client: httpx.AsyncClient, headers: dict, workspace: UUID, actor: UUID):
        self.client = client
        self.headers = headers
        self.workspace = workspace
        self.actor = actor

    # Objective Planning
    async def inspect_sources(self, sources: list[dict], root: str, version: int) -> dict:
        return await rpc_inspect_sources(self.client, self.headers, self.workspace, self.actor, sources, root, version)

    async def knowledge_prompt(self, root: str, version: int, prompt: str) -> dict:
        return await rpc_knowledge_prompt(self.client, self.headers, self.actor, self.workspace, root, version, prompt)

    async def specialist_capacity(self) -> dict:
        return await rpc_specialist_capacity(self.client, self.headers, self.workspace, self.actor)

    async def require_hosted_assignments(self, plan: dict) -> dict:
        return await rpc_require_hosted_assignments(self.client, self.headers, self.workspace, self.actor, plan)

    async def supporting_capabilities(self, intake: dict, plan: dict, workflow: dict, agents: dict) -> dict:
        return await rpc_supporting_capabilities(self.client, self.headers, self.workspace, self.actor, intake, plan, workflow, agents)

    async def record_plan_feasibility(self, objective_id: str, intake_version: int, plan_digest: str,
                                       feasible: bool, blocking_reasons: list[str], type_compatibility: dict) -> dict:
        return await rpc_record_plan_feasibility(self.client, self.headers, self.actor, self.workspace,
                                                  objective_id, intake_version, plan_digest, feasible,
                                                  blocking_reasons, type_compatibility)

    async def record_specialist_isolation(self, objective_id: str, intake_version: int,
                                           isolated: bool, boundary_violations: list[str],
                                           shared_context_nodes: list[str]) -> dict:
        return await rpc_record_specialist_isolation(self.client, self.headers, self.actor, self.workspace,
                                                      objective_id, intake_version, isolated,
                                                      boundary_violations, shared_context_nodes)

    async def replan_on_validation_failure(self, plan: dict, failed_validation: dict) -> dict:
        return await rpc_replan_on_validation_failure(self.client, self.headers, self.actor, self.workspace,
                                                        plan, failed_validation)

    async def handle_dependency_cancellation(self, objective_id: str, intake_version: int,
                                              cancelled_task_id: str, plan: dict) -> dict:
        return await rpc_handle_dependency_cancellation(self.client, self.headers, self.actor, self.workspace,
                                                        objective_id, intake_version, cancelled_task_id, plan)

    async def handle_dependency_recovery(self, objective_id: str, intake_version: int,
                                          recovered_task_id: str, plan: dict) -> dict:
        return await rpc_handle_dependency_recovery(self.client, self.headers, self.actor, self.workspace,
                                                      objective_id, intake_version, recovered_task_id, plan)

    # Capability Policy
    async def validate_dependency_graph(self, plan_steps: list[dict]) -> dict:
        return await rpc_validate_dependency_graph(self.client, self.headers, self.workspace, self.actor, plan_steps)

    async def evaluate_capability_eligibility(self, capability_name: str) -> dict:
        return await rpc_evaluate_capability_eligibility(self.client, self.headers, self.workspace, self.actor, capability_name)

    async def check_runtime_compatibility(self, plan: dict) -> dict:
        return await rpc_check_runtime_compatibility(self.client, self.headers, self.workspace, self.actor, plan)

    async def check_resource_aware_discovery(self, capabilities: list[dict]) -> dict:
        return await rpc_check_resource_aware_discovery(self.client, self.headers, self.workspace, self.actor, capabilities)

    async def check_permission_aware_discovery(self, capabilities: list[dict]) -> dict:
        return await rpc_check_permission_aware_discovery(self.client, self.headers, self.workspace, self.actor, capabilities)

    # AAI execution persistence
    async def record_replan_trigger(self, plan_id: str | None, trigger_type: str,
                                     failed_step_id: str | None, reason: str, context: dict) -> dict:
        return await rpc_record_replan_trigger(self.client, self.headers, self.workspace, self.actor,
                                                plan_id, trigger_type, failed_step_id, reason, context)

    async def record_plan_revision(self, plan_id: str, revision_number: int, steps: list,
                                    dependencies: dict, changed_by: str, change_reason: str) -> dict:
        return await rpc_record_plan_revision(self.client, self.headers, self.workspace, self.actor,
                                               plan_id, revision_number, steps, dependencies, changed_by, change_reason)

    # AAI-05/06/07 execution artifacts
    async def record_execution_step(self, plan_id: str, step_id: str, agent_id: str,
                                     capability: str, arguments: dict, status: str,
                                     started_at: str | None, completed_at: str | None,
                                     result: dict | None, error: str | None,
                                     tokens_used: int, vram_used_mb: int,
                                     execution_time_ms: int, retry_count: int) -> dict:
        return await rpc_record_execution_step(self.client, self.headers, self.workspace, self.actor,
                                                plan_id, step_id, agent_id, capability, arguments,
                                                status, started_at, completed_at, result, error,
                                                tokens_used, vram_used_mb, execution_time_ms, retry_count)

    async def record_delegation(self, plan_id: str, delegation_id: str, parent_step_id: str,
                                 child_steps: list, delegation_type: str,
                                 condition: str | None, status: str) -> dict:
        return await rpc_record_delegation(self.client, self.headers, self.workspace, self.actor,
                                            plan_id, delegation_id, parent_step_id, child_steps,
                                            delegation_type, condition, status)

    async def record_fan_in_result(self, delegation_id: str, child_results: list,
                                    aggregated_result: dict | None, success: bool) -> dict:
        return await rpc_record_fan_in_result(self.client, self.headers, self.workspace, self.actor,
                                               delegation_id, child_results, aggregated_result, success)

    async def record_tool_execution(self, step_id: str, tool_name: str, arguments: dict,
                                     approval_id: str | None, approval_status: str | None,
                                     approval_reason: str | None, result: dict | None,
                                     error: str | None, executed_at: str | None) -> dict:
        return await rpc_record_tool_execution(self.client, self.headers, self.workspace, self.actor,
                                                step_id, tool_name, arguments, approval_id,
                                                approval_status, approval_reason, result, error, executed_at)

    async def record_knowledge_operation(self, operation: str, scope: str, query: str | None,
                                          content: str | None, result: dict | None) -> dict:
        return await rpc_record_knowledge_operation(self.client, self.headers, self.workspace, self.actor,
                                                     operation, scope, query, content, result)

    async def record_redis_dispatch(self, queue_name: str, channel_name: str | None,
                                     task_payload: dict, status: str) -> dict:
        return await rpc_record_redis_dispatch(self.client, self.headers, self.workspace, self.actor,
                                                queue_name, channel_name, task_payload, status)

    async def record_deliverable_artifact(self, plan_id: str, objective_id: str,
                                           deliverable_id: str | None, step_id: str | None,
                                           artifact_kind: str, title: str, content: dict | None,
                                           version: int, storage_ref: str | None,
                                           provenance: dict) -> dict:
        return await rpc_record_deliverable_artifact(self.client, self.headers, self.workspace, self.actor,
                                                      plan_id, objective_id, deliverable_id, step_id,
                                                      artifact_kind, title, content, version,
                                                      storage_ref, provenance)

    async def record_intent_assessment(self, objective_id: str, complexity: str,
                                        required_capabilities: list, estimated_steps: int,
                                        estimated_tokens: int, estimated_vram_mb: int,
                                        confidence: float, reasoning: str) -> dict:
        return await rpc_record_intent_assessment(self.client, self.headers, self.workspace, self.actor,
                                                   objective_id, complexity, required_capabilities,
                                                   estimated_steps, estimated_tokens, estimated_vram_mb,
                                                   confidence, reasoning)

    async def record_structured_plan(self, objective_id: str, plan_id: str, steps: list,
                                      dependencies: dict, total_estimated_tokens: int,
                                      total_estimated_vram_mb: int, status: str,
                                      intent: dict | None) -> dict:
        return await rpc_record_structured_plan(self.client, self.headers, self.workspace, self.actor,
                                                 objective_id, plan_id, steps, dependencies,
                                                 total_estimated_tokens, total_estimated_vram_mb,
                                                 status, intent)

    async def record_agent_identity(self, plan_id: str, agent_id: str, role: str,
                                     capabilities: list, assigned_steps: list,
                                     budget_tokens: int, budget_vram_mb: int) -> dict:
        return await rpc_record_agent_identity(self.client, self.headers, self.workspace, self.actor,
                                                plan_id, agent_id, role, capabilities,
                                                assigned_steps, budget_tokens, budget_vram_mb)

    async def record_dependency_graph(self, plan_id: str, nodes: dict, edges: list,
                                       topological_order: list) -> dict:
        return await rpc_record_dependency_graph(self.client, self.headers, self.workspace, self.actor,
                                                  plan_id, nodes, edges, topological_order)

    async def record_root_budget(self, plan_id: str, budget_id: str, total_tokens: int,
                                  total_vram_mb: int, allocated_tokens: int, allocated_vram_mb: int,
                                  shared_reserve_tokens: int, shared_reserve_vram_mb: int) -> dict:
        return await rpc_record_root_budget(self.client, self.headers, self.workspace, self.actor,
                                             plan_id, budget_id, total_tokens, total_vram_mb,
                                             allocated_tokens, allocated_vram_mb,
                                             shared_reserve_tokens, shared_reserve_vram_mb)

    async def record_plan_validation(self, plan_id: str, valid: bool, errors: list,
                                      warnings: list) -> dict:
        return await rpc_record_plan_validation(self.client, self.headers, self.workspace, self.actor,
                                                 plan_id, valid, errors, warnings)

    async def record_execution_fence(self, resource_id: str, execution_id: str,
                                      timeout_seconds: int) -> dict:
        return await rpc_record_execution_fence(self.client, self.headers, self.workspace, self.actor,
                                                  resource_id, execution_id, timeout_seconds)

    async def release_execution_fence(self, resource_id: str, execution_id: str) -> dict:
        return await rpc_release_execution_fence(self.client, self.headers, self.workspace, self.actor,
                                                  resource_id, execution_id)

    async def discover_connector_capabilities(self) -> dict:
        return await rpc_discover_connector_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_provider_capabilities(self) -> dict:
        return await rpc_discover_provider_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_local_model_capabilities(self) -> dict:
        return await rpc_discover_local_model_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_mcp_capabilities(self) -> dict:
        return await rpc_discover_mcp_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_tool_capabilities(self) -> dict:
        return await rpc_discover_tool_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_worker_capabilities(self) -> dict:
        return await rpc_discover_worker_capabilities(self.client, self.headers, self.workspace, self.actor)

    # Approval API
    async def request_tool_approval(self, tool_name: str, arguments: dict) -> dict:
        return await http_request_tool_approval(self.client, self.headers, self.workspace, self.actor, tool_name, arguments)

    async def change_tool_approval(self, approval_id: UUID, action: str, payload_digest: str) -> dict:
        return await http_change_tool_approval(self.client, self.headers, self.workspace, self.actor, approval_id, action, "")

    async def list_approvals(self) -> list[dict]:
        return await http_list_approvals(self.client, self.headers, self.workspace)

    # Tool API
    async def execute_tool(self, tool_name: str, arguments: dict) -> dict:
        return await http_execute_tool(self.client, self.headers, self.workspace, self.actor, tool_name, arguments)

    async def list_tool_capabilities(self) -> list[dict]:
        return await http_list_tool_capabilities(self.client, self.headers, self.workspace, self.actor)

    # Capability Discovery
    async def discover_connector_capabilities(self) -> dict:
        return await rpc_discover_connector_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_provider_capabilities(self) -> dict:
        return await rpc_discover_provider_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_local_model_capabilities(self) -> dict:
        return await rpc_discover_local_model_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_mcp_capabilities(self) -> dict:
        return await rpc_discover_mcp_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_tool_capabilities(self) -> dict:
        return await rpc_discover_tool_capabilities(self.client, self.headers, self.workspace, self.actor)

    async def discover_worker_capabilities(self) -> dict:
        return await rpc_discover_worker_capabilities(self.client, self.headers, self.workspace, self.actor)


async def get_executor_integrations(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> ExecutorIntegrations:
    """Create an ExecutorIntegrations instance."""
    return ExecutorIntegrations(client, headers, workspace, actor)
-- Same service-only signatures and plan lock as graph receipts. The legacy
-- budget_id response identifies the row, so expose the logical key separately.
begin;
create or replace function private.record_root_budget_impl(
  p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_budget_id uuid,
  p_total_tokens integer, p_total_vram_mb integer, p_allocated_tokens integer,
  p_allocated_vram_mb integer, p_shared_reserve_tokens integer, p_shared_reserve_vram_mb integer
) returns jsonb language plpgsql security definer set search_path='' as $budget$
declare
  saved private.aai_structured_plans%rowtype;
  prior private.aai_root_budgets%rowtype;
  tokens bigint;
  peak integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into saved from private.aai_structured_plans
    where plan_id=p_plan_id and workspace_id=p_workspace and actor_id=p_actor
      and status='validated' for update;
  if not found or not exists(select from private.aai_dependency_graphs
      where plan_id=p_plan_id and workspace_id=p_workspace and actor_id=p_actor) then
    raise exception 'Validated graph unavailable' using errcode='42501';
  end if;
  if jsonb_array_length(saved.steps) not between 1 and 12
    or exists(select from jsonb_array_elements(saved.steps) s
      where jsonb_typeof(s->'executable') is distinct from 'boolean'
        or jsonb_typeof(s->'estimated_tokens') is distinct from 'number'
        or jsonb_typeof(s->'estimated_vram_mb') is distinct from 'number'
        or s->>'estimated_tokens' !~ '^[0-9]+$' or s->>'estimated_vram_mb' !~ '^[0-9]+$') then
    raise exception 'Invalid plan estimates' using errcode='22023';
  end if;
  -- Token costs add. A single device lock serializes VRAM use.
  select sum((s->>'estimated_tokens')::integer), max((s->>'estimated_vram_mb')::integer)
    into tokens,peak from jsonb_array_elements(saved.steps) s where s->'executable'='true';
  if tokens is null or p_budget_id is null
    or p_total_tokens is distinct from saved.total_estimated_tokens
    or p_total_vram_mb is distinct from saved.total_estimated_vram_mb
    or p_allocated_tokens is distinct from tokens or p_allocated_vram_mb is distinct from peak
    or p_total_tokens < tokens or p_total_vram_mb < peak
    or p_shared_reserve_tokens is distinct from p_total_tokens-tokens
    or p_shared_reserve_vram_mb is distinct from p_total_vram_mb-peak then
    raise exception 'Invalid root allocation' using errcode='22023';
  end if;
  select * into prior from private.aai_root_budgets where plan_id=p_plan_id;
  if found then
    if (prior.workspace_id,prior.actor_id,prior.budget_id,prior.total_tokens,prior.total_vram_mb,
        prior.allocated_tokens,prior.allocated_vram_mb,prior.shared_reserve_tokens,prior.shared_reserve_vram_mb)
      is distinct from (p_workspace,p_actor,p_budget_id,p_total_tokens,p_total_vram_mb,
        p_allocated_tokens,p_allocated_vram_mb,p_shared_reserve_tokens,p_shared_reserve_vram_mb)
      or exists(select from private.aai_root_budgets where plan_id=p_plan_id and id<>prior.id) then
      raise exception 'Conflicting root budget' using errcode='23505';
    end if;
  else
    insert into private.aai_root_budgets(workspace_id,actor_id,plan_id,budget_id,total_tokens,total_vram_mb,
      allocated_tokens,allocated_vram_mb,shared_reserve_tokens,shared_reserve_vram_mb)
    values(p_workspace,p_actor,p_plan_id,p_budget_id,p_total_tokens,p_total_vram_mb,
      p_allocated_tokens,p_allocated_vram_mb,p_shared_reserve_tokens,p_shared_reserve_vram_mb)
    returning * into prior;
  end if;
  return jsonb_build_object('state','recorded','budget_id',prior.id,'budget_key',prior.budget_id,
    'plan_id',prior.plan_id,'workspace_id',prior.workspace_id,'actor_id',prior.actor_id,
    'total_tokens',prior.total_tokens,'total_vram_mb',prior.total_vram_mb,
    'allocated_tokens',prior.allocated_tokens,'allocated_vram_mb',prior.allocated_vram_mb,
    'shared_reserve_tokens',prior.shared_reserve_tokens,'shared_reserve_vram_mb',prior.shared_reserve_vram_mb);
end
$budget$;

create or replace function private.record_agent_identity_impl(
  p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_agent_id text, p_role text,
  p_capabilities text[], p_assigned_steps text[], p_budget_tokens integer, p_budget_vram_mb integer
) returns jsonb language plpgsql security definer set search_path='' as $agent$
declare
  saved private.aai_structured_plans%rowtype;
  prior private.aai_agent_identities%rowtype;
  root private.aai_root_budgets%rowtype;
  allocation record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into saved from private.aai_structured_plans
    where plan_id=p_plan_id and workspace_id=p_workspace and actor_id=p_actor
      and status='validated' for update;
  if not found then
    raise exception 'Plan unavailable' using errcode='42501';
  end if;
  select * into root from private.aai_root_budgets
    where plan_id=p_plan_id and workspace_id=p_workspace and actor_id=p_actor;
  if not found or exists(select from private.aai_root_budgets where plan_id=p_plan_id and id<>root.id) then
    raise exception 'Budget unavailable' using errcode='42501';
  end if;
  if p_agent_id is null or p_agent_id !~ ('^agent_'||left(p_plan_id::text,8)||'_([0-9]|1[01])$')
    or nullif(btrim(p_role),'') is null or p_capabilities is distinct from array[p_role]
    or array_ndims(p_assigned_steps) is distinct from 1 or cardinality(p_assigned_steps) not between 1 and 12
    or (select count(distinct key) from unnest(p_assigned_steps) key) <> cardinality(p_assigned_steps) then
    raise exception 'Invalid assignment' using errcode='22023';
  end if;
  select count(*) as matched, count(distinct s->>'source') as sources,
    sum((s->>'estimated_tokens')::integer) as tokens, max((s->>'estimated_vram_mb')::integer) as peak
    into allocation from jsonb_array_elements(saved.steps) s
    where s->>'id'=any(p_assigned_steps) and s->'executable'='true'
      and s->>'capability'=p_role and nullif(s->>'source','') is not null;
  if allocation.matched <> cardinality(p_assigned_steps) or allocation.sources <> 1
    or p_budget_tokens is distinct from allocation.tokens or p_budget_vram_mb is distinct from allocation.peak
    or p_budget_vram_mb > root.allocated_vram_mb then
    raise exception 'Assignment outside plan' using errcode='22023';
  end if;
  select * into prior from private.aai_agent_identities where plan_id=p_plan_id and agent_id=p_agent_id;
  if (found and (prior.workspace_id,prior.actor_id,prior.role,prior.capabilities,prior.assigned_steps,
        prior.budget_tokens,prior.budget_vram_mb) is distinct from
        (p_workspace,p_actor,p_role,p_capabilities,p_assigned_steps,p_budget_tokens,p_budget_vram_mb))
    or exists(select from private.aai_agent_identities a where a.plan_id=p_plan_id
      and a.id is distinct from prior.id and (a.agent_id=p_agent_id or a.assigned_steps && p_assigned_steps)) then
    raise exception 'Conflicting assignment' using errcode='23505';
  end if;
  if prior.id is null then
    if p_budget_tokens + (select coalesce(sum(budget_tokens),0) from private.aai_agent_identities
      where plan_id=p_plan_id) > root.allocated_tokens then
      raise exception 'Root allocation exhausted' using errcode='22023';
    end if;
    insert into private.aai_agent_identities(workspace_id,actor_id,plan_id,agent_id,role,capabilities,
      assigned_steps,budget_tokens,budget_vram_mb)
    values(p_workspace,p_actor,p_plan_id,p_agent_id,p_role,p_capabilities,p_assigned_steps,p_budget_tokens,p_budget_vram_mb)
    returning * into prior;
  end if;
  return jsonb_build_object('state','recorded','identity_id',prior.id,'plan_id',prior.plan_id,
    'workspace_id',prior.workspace_id,'actor_id',prior.actor_id,'agent_id',prior.agent_id,'role',prior.role,
    'capabilities',prior.capabilities,'assigned_steps',prior.assigned_steps,
    'budget_tokens',prior.budget_tokens,'budget_vram_mb',prior.budget_vram_mb);
end
$agent$;
commit;

-- Enforce retained coverage even on direct RPC submissions and after worker handoff.
begin;
create function private.guard_intake_proposal_coverage() returns trigger
language plpgsql security definer set search_path='' as $body$
declare
  original jsonb; requirements jsonb:=new.plan->'requirements'; tasks jsonb:=new.plan->'tasks';
  ids jsonb:='[]'; seen jsonb:='[]'; item jsonb; node jsonb; n integer:=0;
  team jsonb:=new.plan->'local_graph'; operation_graph jsonb:=new.plan->'route_graph';
  direct boolean:=new.plan->>'strategy'='direct'; expected jsonb; specialist jsonb;
begin
  select intake->'deliverables' into original from private.objective_intakes
    where id=new.objective_id and version=new.intake_version and admitted_proposal is null;
  if not found or jsonb_typeof(requirements) is distinct from 'array'
    or jsonb_array_length(requirements)<1 or (original<>'[]'::jsonb and original is distinct from requirements)
    or jsonb_array_length(tasks)<>(case when direct then 1 else jsonb_array_length(requirements)+1 end) then
    raise exception 'Objective coverage changed' using errcode='22023';
  end if;
  for item in select value from jsonb_array_elements(requirements) loop
    n:=n+1;
    if coalesce(item->>'id','') !~ '^[a-z][a-z0-9_-]{0,31}$' or ids ? (item->>'id')
      or jsonb_typeof(item->'after') is distinct from 'array'
      or not (ids @> (item->'after')) or nullif(btrim(item->>'outcome'),'') is null
      or nullif(btrim(item->>'completion'),'') is null or jsonb_typeof(item->'required') is distinct from 'boolean' then
      raise exception 'Duplicate, incomplete or out-of-order objective requirement' using errcode='22023';
    end if;
    ids:=ids||jsonb_build_array(item->>'id');
    if direct then continue; end if;
    node:=tasks->(n-1);
    if node->>'id' is distinct from item->>'id' or node->'after' is distinct from item->'after'
      or node->'deliverables' is distinct from jsonb_build_array(item->>'id')
      or node->'required' is distinct from item->'required'
      or node->'criteria' is distinct from jsonb_build_array(item->>'completion') then
      raise exception 'Incomplete specialist coverage' using errcode='22023';
    end if;
    seen:=seen||(item->'after');
    if jsonb_typeof(team)='object' then
      specialist:=team->'tasks'->(n-1);
      select coalesce(jsonb_agg('part_'||a.ordinality::text order by d.ordinality),'[]'::jsonb)
        into expected from jsonb_array_elements_text(item->'after') with ordinality d
        join jsonb_array_elements_text(ids) with ordinality a on d.value=a.value;
      if specialist->>'id' is distinct from 'part_'||n::text
        or specialist->>'objective' is distinct from (item->>'outcome')||E'\n'||(item->>'completion')
        or specialist->'after' is distinct from expected then
        raise exception 'Specialist assignment changed' using errcode='22023';
      end if;
    end if;
  end loop;
  select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) into expected
    from jsonb_array_elements_text(ids) with ordinality where not (seen ? value);
  node:=tasks->-1;
  if node->'deliverables' is distinct from ids or node->>'action' is distinct from 'local'
    or node->'after' is distinct from (case when direct then '[]'::jsonb else expected end)
    or (not direct and ids ? (node->>'id'))
    or (direct and (jsonb_typeof(team)='object' or jsonb_typeof(operation_graph)='object'))
    or (jsonb_typeof(team)='object' and (jsonb_typeof(operation_graph)='object'
        or jsonb_array_length(team->'tasks')<>n or n not between 2 and 3))
    or (jsonb_typeof(operation_graph)='object' and private.reviewable_graph(operation_graph::text) is distinct from operation_graph)
    or (not direct and new.plan->'blockers'='[]'::jsonb and jsonb_typeof(team) is distinct from 'object'
        and jsonb_typeof(operation_graph) is distinct from 'object') then
    raise exception 'Invalid objective completion graph' using errcode='22023';
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_proposal_coverage() from public,anon,authenticated,service_role;
create trigger objective_proposal_coverage before insert on private.objective_plan_revisions
for each row execute function private.guard_intake_proposal_coverage();

create function private.intake_leg_current(job uuid) returns boolean
language plpgsql security definer set search_path='' as $body$
declare
  i private.objective_intakes%rowtype; d private.route_decisions%rowtype;
  graph_hash text; source_context jsonb; prompt text; expected text;
begin
  select obj.* into i from private.route_legs l join private.objective_intakes obj on obj.id=l.root_id
    where l.id=job and obj.admitted_proposal is not null for share of obj;
  if not found then return true; end if;
  if i.cancelled_at is not null or i.erased_at is not null or i.expires_at<=clock_timestamp()
    or private.job_actor_allowed(i.workspace_id,i.actor_id) is not true then return false; end if;
  select * into d from private.route_decisions where id=job;
  if found and coalesce(i.intake->'models','[]'::jsonb)<>'[]'::jsonb and not (i.intake->'models' ? d.model)
    then return false; end if;
  select graph_planner_digest into graph_hash from private.route_roots where root_id=i.id;
  if graph_hash is not null then
    return private.intake_graph_current(i.workspace_id,i.actor_id,i.id,graph_hash);
  end if;
  if i.intake->'sources'='[]'::jsonb then return true; end if;
  select l.prompt,p.plan->>'context_digest' into prompt,expected from private.local_ai_runs l
    join private.objective_plan_revisions p on p.objective_id=l.id and p.proposal_id=i.admitted_proposal
    where l.id=i.id;
  if not found or expected is null then return false; end if;
  source_context:=private.objective_local_knowledge(i.workspace_id,i.actor_id,i.intake->'sources',prompt);
  return source_context->>'digest'=expected;
end
$body$;
revoke all on function private.intake_leg_current(uuid) from public,anon,authenticated,service_role;

create or replace function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language plpgsql security definer set search_path='' as $body$
begin
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence)
    or private.intake_leg_current(p_id) is not true then return false; end if;
  return private.route_current_before_entitlements(p_id,p_worker,p_fence,p_evidence);
end
$body$;
create function private.guard_intake_child() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if private.intake_leg_current(new.id) is not true then
    raise exception 'Objective model, source or retention changed' using errcode='42501';
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_child() from public,anon,authenticated,service_role;
create trigger intake_child_authority after insert on private.route_legs
for each row when (new.root_id<>new.id) execute function private.guard_intake_child();
create trigger intake_child_publication before update of state on private.durable_jobs
for each row when (new.state='succeeded' and old.state is distinct from new.state and new.kind='local_chat')
execute function private.guard_intake_child();
commit;

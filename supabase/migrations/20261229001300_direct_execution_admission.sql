begin;
-- The synchronous API must observe the same pauses as durable workloads.
create or replace function public.check_workspace_execution_entitlement(
  p_workspace uuid,p_feature text,p_durable_required boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); policy jsonb; state text; permitted boolean; reason text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_feature is null or not p_feature=any(private.entitlement_feature_keys())
    or p_durable_required is null then raise exception 'Workspace execution scope required' using errcode='42501'; end if;
  policy:=private.refresh_workspace_entitlements(p_workspace);
  state:=private.entitlement_effective_state(policy,clock_timestamp());
  permitted:=private.workspace_feature_allowed(p_workspace,p_feature);
  permitted:=permitted and private.workload_admitted(actor,p_workspace,
    case p_feature when 'local_inference' then 'local_chat_enabled' when 'gemini_inference' then 'gemini_chat_enabled'
      when 'chat' then 'chat_response_enabled' when 'agents' then 'agent_run_enabled'
      when 'comparisons' then 'comparison_enabled' when 'workflows' then 'workflow_run_enabled'
      when 'speech' then 'local_speech_enabled' when 'media' then 'neural_media_enabled'
      else p_feature||'_enabled' end);
  if not permitted then
    reason:=case when state<>'active' then 'WORKSPACE_SUBSCRIPTION_INACTIVE' else 'WORKSPACE_FEATURE_RESTRICTED' end;
  elsif p_durable_required and policy is not null then
    permitted:=false; reason:='REGISTERED_DURABLE_COMPUTE_REQUIRED';
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'feature',p_feature,
    'durable_required',p_durable_required,'allowed',permitted,'reason',reason,'state',state,
    'policy_revision',policy->'revision','execution_granted',false);
end
$body$;

create function private.admit_tool_consent()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.require_scope_admission(new.requester_id,new.workspace_id,'tools_enabled');
  perform private.require_scope_admission(new.reviewer_id,new.workspace_id,'tools_enabled');
  return new;
end
$$;
revoke all on function private.admit_tool_consent() from public,anon,authenticated,service_role;
create trigger platform_tool_approval before update on private.direct_tool_consents
  for each row when (new.state='approved' and (old.state<>'approved' or old.claimed_at is null and new.claimed_at is not null))
  execute function private.admit_tool_consent();

create function private.admit_sandbox_permission()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.expires_at>clock_timestamp() then
    perform private.require_scope_admission(new.granted_by,new.workspace_id,'sandbox_enabled');
  end if;
  return new;
end
$$;
revoke all on function private.admit_sandbox_permission() from public,anon,authenticated,service_role;
create trigger platform_sandbox_grant before insert or update on private.aai_sandbox_permissions
  for each row execute function private.admit_sandbox_permission();

create or replace function private.evaluate_capability_eligibility(
    p_id uuid, p_workspace uuid, p_actor uuid, p_capability_name text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    permitted boolean := false;
    legacy boolean := false;
begin
    if auth.role() is distinct from 'service_role' or p_id is null
       or private.job_actor_allowed(p_workspace,p_actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if to_regclass('private.capabilities') is not null then
        select exists(select 1 from private.capabilities
          where name=p_capability_name and (workspace_id=p_workspace or workspace_id is null)
          and available is true) into legacy;
    end if;
    if p_capability_name in ('sha256','line_diff','text_stats') then
        select exists(
            select 1 from private.aai_sandbox_permissions g
            join public.workspace_members m on m.workspace_id=g.workspace_id and m.user_id=g.granted_by
            where g.workspace_id=p_workspace and g.capability=p_capability_name
              and m.status='active' and m.role='owner' and g.expires_at>clock_timestamp()
              and private.workload_admitted(p_actor,p_workspace,'sandbox_enabled')
              and private.workload_admitted(g.granted_by,p_workspace,'sandbox_enabled')
        ) into permitted;
        permitted := permitted and (to_regclass('private.capabilities') is null or legacy);
    else
        permitted := legacy;
    end if;
    return jsonb_build_object('eligible',permitted,'reason',
      case when permitted then 'Authorized' else 'Missing or expired capability permission' end);
end;
$$;
commit;

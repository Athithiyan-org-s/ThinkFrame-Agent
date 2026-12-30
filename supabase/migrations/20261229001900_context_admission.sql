begin;
-- Apply current knowledge policy before resolving retained references. Keep
-- the existing revision, visibility, hash, actor and expiry checks intact.
alter function private.local_evidence(uuid,uuid,jsonb) rename to local_evidence_scoped;
create function private.local_evidence(p_workspace uuid,p_actor uuid,p_refs jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
begin
  if private.workspace_feature_allowed(p_workspace,'knowledge') is not true
      or private.workload_admitted(p_actor,p_workspace,'knowledge_enabled') is not true then
    raise exception 'Context unavailable' using errcode='42501';
  end if;
  return private.local_evidence_scoped(p_workspace,p_actor,p_refs);
end
$$;

alter function private.gemini_sources_current(jsonb,uuid,uuid) rename to gemini_sources_current_scoped;
create function private.gemini_sources_current(p_guards jsonb,p_workspace uuid,p_actor uuid)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  if p_guards is distinct from '[]'::jsonb and (
      private.job_actor_allowed(p_workspace,p_actor) is not true
      or private.workspace_feature_allowed(p_workspace,'knowledge') is not true
      or private.workload_admitted(p_actor,p_workspace,'knowledge_enabled') is not true) then
    return false;
  end if;
  return private.gemini_sources_current_scoped(p_guards,p_workspace,p_actor);
end
$$;
revoke all on function private.local_evidence(uuid,uuid,jsonb),
    private.local_evidence_scoped(uuid,uuid,jsonb),
    private.gemini_sources_current(jsonb,uuid,uuid),
    private.gemini_sources_current_scoped(jsonb,uuid,uuid)
  from public,anon,authenticated,service_role;
commit;

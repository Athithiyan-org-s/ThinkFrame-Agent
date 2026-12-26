-- The original job remains the only copy of generated text.
create function public.objective_interpretation_result(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid := auth.uid();
  binding jsonb;
  released jsonb;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective unavailable' using errcode='42501';
  end if;
  select jsonb_build_object('model',d.model,'proposal_id',p.proposal_id,
      'input_digest',p.plan->>'prompt_digest') into binding
    from private.objective_intakes i
    join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
    join private.route_decisions d on d.id=i.id
    where i.id=p_id and i.actor_id=actor and i.workspace_id=p_workspace and i.version=p_version
      and p.intake_version=i.version and p.decision='accepted' and i.cancelled_at is null
      and i.erased_at is null and i.expires_at>clock_timestamp()
      and i.intake->'interpretation_only'='true'::jsonb and p.plan->'interpretation_only'='true'::jsonb
    for share of i,p,d;
  if not found then return '{}'::jsonb; end if;
  released := private.route_release(p_workspace,actor,p_id);
  if released->>'kind' in ('local_chat','gemini_chat') then
    return binding || released;
  end if;
  return '{}'::jsonb;
end $$;
revoke all on function public.objective_interpretation_result(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_interpretation_result(uuid,uuid,integer) to authenticated;

-- The shared evidence excerpt is bounded to 800 characters. A private
-- objective read can show the full answer only while that release is live.
begin;
create function public.objective_direct_result(p_workspace uuid,p_id uuid,p_version integer,p_proposal uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  job private.durable_jobs%rowtype;
  released jsonb;
  answer text;
  reason text;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective unavailable' using errcode='42501';
  end if;
  perform 1 from private.objective_intakes i
    join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
    join private.route_roots r on r.root_id=i.id
    join private.route_legs l on l.root_id=r.root_id and l.id=i.id
    where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=actor and i.version=p_version
      and i.admitted_proposal=p_proposal and p.intake_version=i.version and p.decision='accepted'
      and p.plan->>'strategy'='direct' and p.plan->'interpretation_only' is distinct from 'true'::jsonb
      and i.intake->'interpretation_only' is distinct from 'true'::jsonb
      and not r.graph_requested and r.graph_plan is null and r.stopped_at is null
      and i.cancelled_at is null and i.erased_at is null and i.expires_at>clock_timestamp()
    for share of i,p,r,l;
  if not found then return '{}'::jsonb; end if;

  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=actor
    and kind in ('local_chat','gemini_chat') and state='succeeded' and cancel_requested_at is null
    and error_code is null for share;
  if not found then return '{}'::jsonb; end if;
  released:=private.route_release(p_workspace,actor,p_id);
  if released->>'kind' is distinct from job.kind then return '{}'::jsonb; end if;
  if job.kind='local_chat' then
    answer:=job.result->>'text';
    reason:=job.result->>'finish_reason';
  else
    -- Reuse the settled zero-cost projection. Never read the held answer.
    select private.gemini_chat_projection(job,g)->>'answer',g.finish_reason into answer,reason
      from private.gemini_chat_runs g where g.id=p_id and g.expires_at>clock_timestamp()
        and g.objective_stopped_at is null for share;
  end if;
  if nullif(btrim(answer),'') is null or released->>'digest' is distinct from
      encode(sha256(convert_to(answer,'UTF8')),'hex') then return '{}'::jsonb; end if;
  return jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',actor,'version',p_version,
    'proposal_id',p_proposal,'kind',job.kind,'text',answer,'digest',released->>'digest','finish_reason',reason);
end $$;
revoke all on function public.objective_direct_result(uuid,uuid,integer,uuid) from public,anon,authenticated,service_role;
grant execute on function public.objective_direct_result(uuid,uuid,integer,uuid) to authenticated;
commit;

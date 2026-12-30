-- Requires 18000, 19000, route inventory and the existing dispatch guard.
begin;
create table private.reviewed_turns(
 id uuid primary key references private.gemini_chat_runs on delete cascade,
 binding text not null check(binding ~ '^[a-f0-9]{64}$'),
 evidence text not null check(evidence ~ '^[a-f0-9]{64}$'),
 decision text not null check(decision ~ '^[a-f0-9]{64}$')
);
alter table private.reviewed_turns enable row level security;
alter table private.reviewed_turns force row level security;
revoke all on private.reviewed_turns from public,anon,authenticated,service_role;

create function public.submit_reviewed_turn(p_workspace uuid,p_source uuid,p_action text,p_id uuid,
  p_prompt text,p_max_output integer,p_model text,p_consent boolean,p_binding text,p_evidence text,p_decision text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); result jsonb; saved private.reviewed_turns%rowtype;
begin
  if actor is null or p_consent is distinct from true or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Explicit consent required' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into saved from private.reviewed_turns where id=p_id for update;
  if found then
    if (saved.binding,saved.evidence,saved.decision) is distinct from (p_binding,p_evidence,p_decision) then
      raise exception 'Decision changed' using errcode='23505'; end if;
  elsif exists(select from private.durable_jobs where id=p_id) then
    raise exception 'Request ID in use' using errcode='23505'; end if;
  perform 1 from private.ai_gemini_owner_connections c
    join private.gemini_chat_runs r on r.account_id=c.account_id and r.credential_id=c.credential_id and r.model_id=c.model_id
    join private.durable_jobs j on j.id=r.id
    where j.workspace_id=p_workspace and j.actor_id=actor and r.id=p_source and r.expires_at>clock_timestamp()
      and c.workspace_id=p_workspace and c.user_id=actor and c.model_id=p_model
      and private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=p_binding for share of c,r,j;
  if not found or not exists(select from jsonb_array_elements(private.route_models(p_workspace)) x
        where x->>'binding'=p_binding and x->>'primary_model'='true') then
    raise exception 'Review expired' using errcode='42501'; end if;
  result:=public.submit_authorized_gemini_turn(p_workspace,p_source,p_action,p_id,p_prompt,p_max_output,p_model,p_consent);
  if saved.id is null then insert into private.reviewed_turns values(p_id,p_binding,p_evidence,p_decision); end if;
  return result;
end $$;
revoke all on function public.submit_reviewed_turn(uuid,uuid,text,uuid,text,integer,text,boolean,text,text,text)
 from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_turn(uuid,uuid,text,uuid,text,integer,text,boolean,text,text,text) to authenticated;

create function private.turn_still_current(i uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select from private.reviewed_turns where id=i) then return true; end if;
  perform 1 from private.reviewed_turns t
    join private.gemini_chat_runs r on r.id=t.id
    join private.durable_jobs j on j.id=r.id
    join private.gemini_chat_runs src on src.id=r.source_turn
    join private.durable_jobs source_job on source_job.id=src.id
    join private.ai_gemini_owner_connections c on c.account_id=r.account_id and c.credential_id=r.credential_id
     and c.model_id=r.model_id and c.user_id=j.actor_id and c.workspace_id=j.workspace_id
    where t.id=i and src.expires_at>clock_timestamp()
      and (source_job.workspace_id,source_job.actor_id,src.conversation_id)=(j.workspace_id,j.actor_id,r.conversation_id)
      and (r.turn_kind<>'continue' or private.gemini_chat_projection(source_job,src)->>'answer_state'='available')
      and private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=t.binding
    for share of c,src,source_job;
  return found;
end $$;
revoke all on function private.turn_still_current(uuid) from public,anon,authenticated,service_role;
create or replace function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; d private.route_decisions%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id and worker_id=p_worker and fence=p_fence
    and state='running' and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id) for share;
  if not found then return false; end if;
  if exists(select from private.reviewed_turns where id=p_id and evidence is distinct from p_evidence)
     or not private.turn_still_current(p_id) then return false; end if;
  select * into d from private.route_decisions where id=p_id;
  if not found then return true; end if;
  if d.source_id is not null and private.route_source(j.workspace_id,j.actor_id,d.source_id)->>'digest'
      is distinct from d.source_digest then return false; end if;
  if j.kind='local_chat' then return true; end if;
  return d.evidence is not distinct from p_evidence and exists(
    select from private.ai_gemini_owner_connections c where c.user_id=j.actor_id and c.workspace_id=j.workspace_id
      and c.model_id=d.model and private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=d.binding);
end $$;
create or replace function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare status text; d private.route_decisions%rowtype; q private.durable_jobs%rowtype;
begin
  status:=private.mark_with_root_budget(p_id,p_worker,p_fence);
  if status='MARKED' then
    if not private.turn_still_current(p_id) then raise exception 'Turn expired' using errcode='TF604'; end if;
    select a.* into d from private.gemini_chat_runs r join private.route_decisions a
      on a.id=coalesce(r.objective_root_id,r.id) where r.id=p_id;
    if found then
      select * into strict q from private.durable_jobs where id=p_id;
      perform 1 from private.ai_gemini_owner_connections c where c.workspace_id=q.workspace_id
        and c.user_id=q.actor_id and c.model_id=d.model and
        private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=d.binding for share;
      if not found or (d.source_id is not null and private.route_source(q.workspace_id,q.actor_id,d.source_id)->>'digest'
        is distinct from d.source_digest) then
        raise exception 'Route revoked' using errcode='TF604'; end if;
    end if;
  end if;
  return status;
exception when sqlstate 'TF604' then return 'CONTEXT_REVOKED';
end $$;
commit;

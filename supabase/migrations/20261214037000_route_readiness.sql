-- After 036000. The worker publishes availability for its own exact BYOK
-- revision without giving the API access to Vault or credential identifiers.
begin;
create table private.hosted_listener (
  workspace_id uuid not null references public.workspaces on delete cascade,
  actor_id uuid not null references auth.users on delete cascade,
  binding text not null,
  profile text not null,
  input_bound integer not null,
  seen_at timestamptz not null,
  primary key(workspace_id,actor_id)
);
alter table private.hosted_listener enable row level security;
alter table private.hosted_listener force row level security;
revoke all on private.hosted_listener from public,anon,authenticated,service_role;

create function public.hosted_listener_poll(p_actor uuid,p_workspace uuid,p_account uuid,
  p_credential uuid,p_model text,p_profile text,p_bound integer)
returns boolean language plpgsql security definer set search_path='' as $$
declare c private.ai_gemini_owner_connections%rowtype;
begin
  select * into c from private.ai_gemini_owner_connections where workspace_id=p_workspace and user_id=p_actor
    and account_id=p_account and credential_id=p_credential and model_id=p_model;
  if not found or not private.job_actor_allowed(p_workspace,p_actor)
    or coalesce(p_profile,'') !~ '^[a-f0-9]{64}$' or p_bound is null or p_bound not between 1 and 999999 then
    return false; end if;
  insert into private.hosted_listener values(p_workspace,p_actor,
    private.route_binding(p_account,p_credential,c.revision,p_model),p_profile,p_bound,clock_timestamp())
    on conflict(workspace_id,actor_id) do update set binding=excluded.binding,profile=excluded.profile,
      input_bound=excluded.input_bound,seen_at=excluded.seen_at;
  return true;
end $$;

create function public.hosted_route_readiness(p_workspace uuid,p_model text,p_binding text,
  p_profile text,p_bound integer,p_maximum integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); policy jsonb; live boolean; quota boolean;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_maximum is null
    or p_maximum not between 1 and 512 or p_bound is null or p_bound not between 1 and 999999 then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select exists(select from private.hosted_listener l join private.ai_gemini_owner_connections c
    on c.workspace_id=l.workspace_id and c.user_id=l.actor_id and c.model_id=p_model
    where l.actor_id=actor and l.workspace_id=p_workspace and l.profile=p_profile and l.input_bound=p_bound
      and l.binding=p_binding and l.binding=private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)
      and l.seen_at>clock_timestamp()-interval '45 seconds') into live;
  select live and count(*)=4 into quota from private.ai_scoped_quota_windows w
    where (w.scope_kind,w.scope_key) in (('provider','gemini'),('model','gemini:'||p_model),
      ('user',actor::text),('workspace',p_workspace::text)) and w.window_start<=clock_timestamp()
      and w.window_end>clock_timestamp() and w.requests_used<w.request_limit
      and w.token_limit-w.tokens_reserved>=p_bound+p_maximum;
  policy:=public.hosted_effect_capacity(p_workspace);
  return jsonb_build_object('actor_id',actor,'workspace_id',p_workspace,'live',live,'quota',quota,
    'effect_capacity',policy->>'scope_status' in ('inactive','configured') and
      (policy->>'own_claimed')::bigint=0 and (policy->>'own_uncertain')::bigint=0);
end $$;

-- Keep all historic guards and check the retained source again in the
-- transaction marking the irreversible external dispatch, including children.
alter function private.mark_durable_job_effect_impl(uuid,uuid,bigint) rename to mark_with_root_budget;
revoke all on function private.mark_with_root_budget(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare status text; d private.route_decisions%rowtype; q private.durable_jobs%rowtype;
begin
  status:=private.mark_with_root_budget(p_id,p_worker,p_fence);
  if status='MARKED' then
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
create or replace function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path='' as $$
  select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence)
$$;
revoke all on function private.mark_durable_job_effect_impl(uuid,uuid,bigint),
 public.hosted_listener_poll(uuid,uuid,uuid,uuid,text,text,integer),
 public.hosted_route_readiness(uuid,text,text,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint),
 public.hosted_listener_poll(uuid,uuid,uuid,uuid,text,text,integer) to service_role;
grant execute on function public.hosted_route_readiness(uuid,text,text,text,integer,integer) to authenticated;
commit;

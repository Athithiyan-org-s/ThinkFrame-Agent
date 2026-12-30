begin;

-- Consent is mandatory even while the independent operator capacity policy is
-- disabled. Existing quota windows remain independently mandatory as well.
create or replace function private.gemini_effect_capacity_allowed(q public.ai_free_quota_reservations)
returns boolean language plpgsql security definer set search_path='' as $$
declare policy private.gemini_effect_policy%rowtype; r private.gemini_chat_runs%rowtype;
  j private.durable_jobs%rowtype; lim record; used bigint; n integer; ceiling bigint;
begin
  update private.gemini_effect_policy set serial=serial+1
    where singleton returning * into strict policy;

  select * into j from private.durable_jobs where id=q.request_id;
  if not found or (j.kind,j.resource_id,j.actor_id,j.workspace_id,j.state) is distinct from
     ('gemini_chat',q.request_id,q.user_id,q.workspace_id,'running') or
     j.cancel_requested_at is not null or j.deadline<=clock_timestamp() or
     j.lease_until<=clock_timestamp() or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    return false;
  end if;

  select * into r from private.gemini_chat_runs where id=j.id;
  if not found or (r.account_id,r.credential_id,r.model_id) is distinct from
    (q.account_id,q.credential_id,q.model_id) or r.expires_at<=clock_timestamp() or
    r.dispatch_consented_at is null or r.dispatch_consented_at>clock_timestamp() or
    r.dispatch_consented_at+interval '5 minutes'<=clock_timestamp() or
    r.dispatch_consent_digest is distinct from
      private.gemini_effect_binding(j,r,r.dispatch_consent_kind) or
    not private.ai_gemini_owner_matches(q.account_id,q.credential_id,q.user_id,q.workspace_id,q.model_id) then
    return false;
  end if;

  -- Every Gemini effect must still own the original provider/model/workspace/
  -- user quota charges, regardless of whether operator capacity is enabled.
  select count(*),min(c.token_ceiling) into n,ceiling
    from private.ai_scoped_quota_charges c
    join private.ai_scoped_quota_windows w on
      (w.scope_kind,w.scope_key,w.window_start,w.window_end)=
      (c.scope_kind,c.scope_key,c.window_start,c.window_end)
    where c.request_id=q.request_id and (c.scope_kind,c.scope_key) in
      (('provider','gemini'),('model','gemini:'||q.model_id),
       ('workspace',q.workspace_id::text),('user',q.user_id::text))
      and w.window_start<=clock_timestamp() and w.window_end>clock_timestamp()
      and w.requests_used>=1 and w.tokens_reserved>=c.token_ceiling;
  if n<>4 or ceiling is null or ceiling<r.max_output then return false; end if;

  if not policy.enforced then return true; end if;
  if policy.valid_until is null or policy.valid_until<=clock_timestamp() then return false; end if;

  n:=0;
  for lim in
    select * from private.gemini_effect_limits l
    where (l.scope_kind,l.scope_key) in
      (('provider','gemini'),('model','gemini:'||q.model_id),
       ('workspace',q.workspace_id::text),('user',q.user_id::text),
       ('account',q.account_id::text))
  loop
    n:=n+1;
    select count(*) into used
      from public.ai_free_quota_reservations a
      join public.ai_free_accounts acc on acc.id=a.account_id and acc.provider_id='gemini'
      where a.request_id<>q.request_id
        and a.execution_state in ('claimed','ambiguous')
        and (lim.scope_kind='provider'
          or (lim.scope_kind='model' and a.model_id=q.model_id)
          or (lim.scope_kind='workspace' and a.workspace_id=q.workspace_id)
          or (lim.scope_kind='user' and a.user_id=q.user_id)
          or (lim.scope_kind='account' and a.account_id=q.account_id));
    if used>=lim.max_outstanding then return false; end if;
  end loop;
  return n=5;
end $$;

-- Revalidate the exact consent at the final fenced effect boundary even when
-- the optional capacity policy is inactive. An unbound pre-migration request
-- must not become authorized merely because the policy is currently off.
create or replace function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare status text; q public.ai_free_quota_reservations%rowtype;
begin
  begin
    status:=private.mark_job_with_lineage(p_id,p_worker,p_fence);
    if status='MARKED' and exists(
      select 1 from private.durable_jobs where id=p_id and kind='gemini_chat'
    ) then
      select * into q from public.ai_free_quota_reservations
        where request_id=p_id and execution_state='claimed'
          and claimed_until>clock_timestamp();
      if not found or not private.gemini_effect_capacity_allowed(q) then
        raise exception 'Gemini effect denied' using errcode='TF601';
      end if;
    end if;
    return status;
  exception when sqlstate 'TF601' then
    return 'CONTEXT_REVOKED';
  end;
end $$;

create or replace function public.gemini_turn(
  p_workspace uuid,p_source uuid,p_action text,p_id uuid,
  p_prompt text,p_max_output integer,p_offset integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  -- The legacy entry point is read-only. All edit/continue/regenerate writes
  -- must use submit_authorized_gemini_turn and its explicit consent binding.
  if p_action is distinct from 'thread' or p_id is not null
     or p_prompt is not null or p_max_output is not null
     or p_offset is null or p_offset<0 or p_offset>100000 then
    raise exception 'Explicit turn consent required' using errcode='42501';
  end if;
  return private.gemini_turn_impl(
    p_workspace,p_source,'thread',null,null,null,p_offset
  );
end $$;

-- Remove legacy write entry points and direct private implementation grants.
-- The consent-bound security-definer wrappers from 20261214018000 remain the
-- only caller-facing Gemini submission/edit/route entry points.
revoke all on function public.submit_gemini_chat(uuid,uuid,text,integer),
  public.gemini_reroute(uuid,uuid,uuid,text,boolean,text,integer)
  from public,anon,authenticated,service_role;

revoke all on function private.submit_gemini_chat_impl(uuid,uuid,text,integer),
  private.gemini_turn_impl(uuid,uuid,text,uuid,text,integer,integer),
  private.gemini_reroute_impl(uuid,uuid,uuid,text,boolean,text,integer),
  private.hybrid_root_impl(uuid,uuid,text,integer,boolean),
  private.submit_context_gemini_impl(uuid,uuid,text,integer,text,boolean),
  private.submit_observed_route_impl(uuid,uuid,uuid,text,boolean,text,integer,text)
  from public,anon,authenticated,service_role;

commit;

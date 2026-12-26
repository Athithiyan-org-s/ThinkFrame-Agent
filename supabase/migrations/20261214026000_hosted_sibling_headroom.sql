-- Prepared source only. Restrict optional paired admission; do not change single-flight defaults.
begin;
create function private.gemini_sibling_headroom(w uuid,u uuid,a uuid,m text,additional integer)
returns boolean language plpgsql volatile security definer set search_path='' as $$
declare lim record; used bigint; n integer:=0;
begin
  if additional is null or additional not in (0,2) then return false; end if;
  for lim in select * from private.gemini_effect_limits l where (l.scope_kind,l.scope_key) in
    (('provider','gemini'),('model','gemini:'||m),('workspace',w::text),('user',u::text),('account',a::text))
  loop
    n:=n+1;
    -- Count pending admissions as well as claimed and ambiguous effects.
    -- UNION counts a request only once, including a running job with a claim.
    select count(*) into used from (
      select q.request_id as id from public.ai_free_quota_reservations q
      join public.ai_free_accounts acc on acc.id=q.account_id and acc.provider_id='gemini'
      where q.execution_state in ('claimed','ambiguous')
      and (lim.scope_kind='provider' or (lim.scope_kind='model' and q.model_id=m)
        or (lim.scope_kind='workspace' and q.workspace_id=w)
        or (lim.scope_kind='user' and q.user_id=u) or (lim.scope_kind='account' and q.account_id=a))
      union
      select j.id from private.durable_jobs j join private.gemini_chat_runs r using(id)
      where j.kind='gemini_chat' and j.state in ('queued','running')
      and (lim.scope_kind='provider' or (lim.scope_kind='model' and r.model_id=m)
        or (lim.scope_kind='workspace' and j.workspace_id=w)
        or (lim.scope_kind='user' and j.actor_id=u) or (lim.scope_kind='account' and r.account_id=a))
    ) outstanding;
    if used+additional>lim.max_outstanding then return false; end if;
  end loop;
  return n=5;
end $$;
revoke all on function private.gemini_sibling_headroom(uuid,uuid,uuid,text,integer)
  from public,anon,authenticated,service_role;
create or replace function public.gemini_sibling_policy(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r private.gemini_chat_runs%rowtype; p private.gemini_sibling_policies%rowtype;
begin
  if u is null or not private.job_actor_allowed(p_workspace,u) then raise exception 'Forbidden' using errcode='42501'; end if;
  select r0.* into r from private.gemini_chat_runs r0 join private.durable_jobs j on j.id=r0.id
    where r0.id=p_root and j.actor_id=u and j.workspace_id=p_workspace and j.kind='gemini_chat'
      and j.state='succeeded' and r0.expires_at>clock_timestamp() and r0.objective_stopped_at is null;
  select * into p from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u;
  if r.id is null or p.revision is null or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
      r.credential_id,r.model_id,p.revision,p.capacity_revision)
    or not private.gemini_sibling_headroom(p_workspace,u,r.account_id,r.model_id,2) then
    return jsonb_build_object('root_id',p_root,'workspace_id',p_workspace,'actor_id',u,'revision',null);
  end if;
  return jsonb_build_object('root_id',p_root,'workspace_id',p_workspace,'actor_id',u,'revision',p.revision);
end $$;

create or replace function public.submit_confirmed_gemini_siblings(p_workspace uuid,p_root uuid,p_revision integer,p_children jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r private.gemini_chat_runs%rowtype; p private.gemini_sibling_policies%rowtype;
  g private.gemini_effect_policy%rowtype; item jsonb; payload jsonb; ids uuid[]:='{}';
  hashes text[]:='{}'; digests text[]:='{}'; n integer; sources uuid[]; results jsonb:='[]';
  b private.gemini_sibling_batches%rowtype;
begin
  if u is null or not private.job_actor_allowed(p_workspace,u) or p_revision is null or p_revision<1
    or jsonb_typeof(p_children) is distinct from 'array' or jsonb_array_length(p_children)<>2 then
    raise exception 'Two separately consented siblings required' using errcode='42501'; end if;
  for item in select value from jsonb_array_elements(p_children) loop
    if jsonb_typeof(item) is distinct from 'object' or
      (select count(*) from jsonb_object_keys(item))<>6 or item->'consent' is distinct from 'true'::jsonb
      or coalesce(item->>'id','') !~ '^[0-9a-f-]{36}$'
      or jsonb_typeof(item->'prompt') is distinct from 'string' or octet_length(item->>'prompt') not between 1 and 4000
      or coalesce(item->>'max_output','') !~ '^[0-9]{1,3}$' or (item->>'max_output')::integer not between 1 and 256
      or coalesce(item->>'digest','') !~ '^[a-f0-9]{64}$'
      or jsonb_typeof(item->'sources') is distinct from 'array' or jsonb_array_length(item->'sources')>2 then
      raise exception 'Invalid sibling consent' using errcode='22023'; end if;
    payload:=private.hosted_objective_payload(item->>'prompt');
    if payload is null or payload->>'root' is distinct from p_root::text or payload->>'node' in ('answer','plan')
      or jsonb_typeof(payload->'assignment') is distinct from 'string' then
      raise exception 'Only specialist siblings can be admitted' using errcode='22023'; end if;
    ids:=array_append(ids,(item->>'id')::uuid);
    hashes:=array_append(hashes,private.gemini_sibling_payload_hash((item->>'id')::uuid,item->>'prompt',(item->>'max_output')::integer));
    digests:=array_append(digests,item->>'digest');
  end loop;
  if ids[1]=ids[2] or p_root=any(ids) then raise exception 'Invalid sibling identity' using errcode='22023'; end if;
  for item in select value from jsonb_array_elements(p_children) loop
    if exists(select 1 from jsonb_array_elements_text(item->'sources') x(value) where x.value::uuid=any(ids)) then
      raise exception 'Dependent requests are not siblings' using errcode='22023'; end if;
  end loop;
  select r0.* into r from private.gemini_chat_runs r0 join private.durable_jobs j on j.id=r0.id
    where r0.id=p_root and j.actor_id=u and j.workspace_id=p_workspace and j.kind='gemini_chat'
      and j.state='succeeded' and r0.expires_at>clock_timestamp() and r0.objective_stopped_at is null
      for update of r0 for share of j;
  if not found or private.hosted_objective_payload(r.prompt)->>'intake' not in
      ('bounded-v8','context-v4','structured-v2','context-structured-v2') then
    raise exception 'Versioned retained objective required' using errcode='42501'; end if;
  select * into p from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u;
  if not found or p.revision<>p_revision or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
    r.credential_id,r.model_id,p.revision,p.capacity_revision) then raise exception 'Sibling policy changed' using errcode='42501'; end if;

  -- Serialize against ordinary submissions using the same advisory locks.
  -- Acquire both ID locks in a deterministic order before the actor lock.
  perform pg_advisory_xact_lock(hashtextextended(id::text,0)) from unnest(ids) id order by id;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||u::text,10));
  select * into b from private.gemini_sibling_batches where root_id=p_root;
  if found then
    if (b.first_id,b.second_id,b.first_hash,b.second_hash,b.first_digest,b.second_digest,b.policy_revision)
      is distinct from (ids[1],ids[2],hashes[1],hashes[2],digests[1],digests[2],p_revision)
      then raise exception 'Sibling consent already consumed' using errcode='23505'; end if;
    -- A repeated identical request can only read the existing pair.
    return jsonb_build_array(private.read_gemini_chat_impl(ids[1],p_workspace),private.read_gemini_chat_impl(ids[2],p_workspace));
  end if;
  if exists(select 1 from private.durable_jobs j where j.id=any(ids) or
       (j.workspace_id=p_workspace and j.actor_id=u and j.kind='gemini_chat' and j.state in ('queued','running'))) then
    raise exception 'Sibling admission requires an idle queue' using errcode='23505'; end if;
  insert into private.gemini_sibling_batches(root_id,workspace_id,actor_id,account_id,credential_id,model_id,
    capacity_revision,policy_revision,first_id,second_id,first_hash,second_hash,first_digest,second_digest,admission_tx)
    values(p_root,p_workspace,u,r.account_id,r.credential_id,r.model_id,p.capacity_revision,p.revision,
      ids[1],ids[2],hashes[1],hashes[2],digests[1],digests[2],txid_current());
  for n in 1..2 loop
    item:=p_children->(n-1);
    select coalesce(array_agg(value::uuid order by ord),'{}'::uuid[]) into sources
      from jsonb_array_elements_text(item->'sources') with ordinality x(value,ord);
    results:=results||jsonb_build_array(public.submit_confirmed_gemini_child(p_root,ids[n],p_workspace,
      item->>'prompt',(item->>'max_output')::integer,sources,digests[n],true));
    update private.gemini_chat_runs set sibling_policy_revision=p.revision,sibling_capacity_revision=p.capacity_revision
      where id=ids[n] and objective_root_id=p_root;
    if not found then raise exception 'Sibling lineage unavailable' using errcode='23505'; end if;
  end loop;
  -- The original child ledger enforces deterministic IDs, released source
  -- receipts and atomic support reservations. Recheck policy after enqueue
  -- locks (account before policy), so an operator revision cannot race commit.
  update private.gemini_effect_policy set serial=serial+1 where singleton returning * into strict g;
  perform 1 from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u for share;
  if g.revision<>p.capacity_revision or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
    r.credential_id,r.model_id,p.revision,p.capacity_revision) then
    raise exception 'Sibling policy changed during admission' using errcode='42501'; end if;
  -- Both queued children are already counted by this restrictive check.
  if not private.gemini_sibling_headroom(p_workspace,u,r.account_id,r.model_id,0) then
    raise exception 'Independent sibling headroom unavailable' using errcode='42501'; end if;
  return results;
end $$;


commit;

-- Requires 34000 decisions, 37000 effect guard and 40000 budget repair.
begin;
alter table private.route_decisions add column grouped boolean not null default false;
create table private.route_roots(
 root_id uuid primary key references private.route_decisions(id) on delete cascade,
 hosted_limit integer not null check(hosted_limit between 2 and 4001280),
 hosted_reserved integer not null default 0 check(hosted_reserved between 0 and hosted_limit),
 local_output_reserved integer not null default 0 check(local_output_reserved between 0 and 5120),
 revision integer not null default 0 check(revision between 0 and 16),
 expires_at timestamptz not null
);
create table private.route_legs(
 id uuid primary key references private.route_decisions(id) on delete cascade,
 root_id uuid not null references private.route_roots(root_id) on delete cascade,
 revision integer not null, unique(root_id,revision),
 hosted_tokens integer not null, local_output integer not null
);
alter table private.route_roots enable row level security;
alter table private.route_roots force row level security;
alter table private.route_legs enable row level security;
alter table private.route_legs force row level security;
revoke all on private.route_roots,private.route_legs from public,anon,authenticated,service_role;

-- Recheck every retained predecessor, even when an earlier worker already
-- released a later result. History cleanup must never refund a reservation.
create function private.route_release(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; body text; released jsonb;
begin
  if s is null then return null; end if;
  select q.* into j from private.durable_jobs q join private.route_decisions d on d.id=q.id
    where q.id=s and q.workspace_id=w and q.actor_id=a 
      and q.state='succeeded' and q.cancel_requested_at is null for share of q;
  if not found then return null; end if;
  if j.kind='local_chat' and exists(select from private.local_ai_runs where id=s and expires_at>clock_timestamp()) then
    body:=j.result->>'text';
  elsif j.kind='gemini_chat' then
    select private.gemini_chat_projection(j,r) into released from private.gemini_chat_runs r
      where r.id=s and r.objective_stopped_at is null and r.expires_at>clock_timestamp();
    if released->>'answer_state'='available' then body:=released->>'answer'; end if;
  end if;
  if length(btrim(body))>0 then
    return jsonb_build_object('kind',j.kind,'excerpt',left(body,800),
      'digest',encode(sha256(convert_to(body,'UTF8')),'hex'));
  end if;
  return null;
end $$;


revoke all on function private.route_release(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create or replace function private.route_source(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare current_id uuid:=s; expected text; item jsonb; released jsonb;
  tree private.route_roots%rowtype; parent_id uuid; hops integer:=0;
begin
  if s is null or not private.job_actor_allowed(w,a) then return null; end if;
  select t.* into tree from private.route_legs l join private.route_roots t using(root_id)
    where l.id=s and t.expires_at>clock_timestamp();
  if not found then
    -- Legacy standalone decisions remain usable only as the start of a fresh tree.
    if exists(select from private.route_decisions d where d.id=s and d.source_id is null and not d.grouped)
      and not exists(select from private.route_legs l where l.id=s) then
      return private.route_release(w,a,s);
    end if;
    return null;
  end if;
  loop
    hops:=hops+1;
    if hops>17 then return null; end if;
    item:=private.route_release(w,a,current_id);
    if item is null or (expected is not null and item->>'digest' is distinct from expected) then return null; end if;
    if current_id=s then released:=item; end if;
    select d.source_id,d.source_digest into parent_id,expected from private.route_decisions d
      where d.id=current_id;
    if not found then return null; end if;
    if not exists(select from private.route_legs l where l.id=current_id and l.root_id=tree.root_id) then
      if parent_id is not null or not exists(select from private.route_decisions
          where id=tree.root_id and source_id=current_id) then return null; end if;
    end if;
    exit when parent_id is null;
    current_id:=parent_id;
  end loop;
  return released||jsonb_build_object('budget',to_jsonb(tree));
end $$;
create or replace function public.intelligence_inventory(p_workspace uuid,p_hosted boolean,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'models',case when p_hosted then private.route_models(p_workspace) else '[]'::jsonb end,
    'source',private.route_source(p_workspace,actor,p_source),
    'local_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='local_chat' and state in ('queued','running')),
    'hosted_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running','reconciliation_required')),
    'history',(select coalesce(jsonb_agg(to_jsonb(h)),'[]'::jsonb) from (
      select d.id,d.model,d.source_id,d.decision,q.created_at,q.deadline,q.kind,q.state,q.error_code,l.root_id,l.revision,l.hosted_tokens,l.local_output,to_jsonb(t) as budget
      from private.durable_jobs q join private.route_decisions d on d.id=q.id
      left join private.route_legs l on l.id=d.id left join private.route_roots t on t.root_id=l.root_id
      where q.workspace_id=p_workspace and q.actor_id=actor and (
        exists(select from private.local_ai_runs where id=q.id and expires_at>clock_timestamp())
        or exists(select from private.gemini_chat_runs where id=q.id and expires_at>clock_timestamp()))
      order by q.created_at desc,q.id limit 40) h));
end $$;

revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean) from public,anon,authenticated,service_role;
create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
    p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
    p_decision text,p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.route_roots%rowtype; root uuid:=p_id; hosted integer:=0; local_tokens integer:=0; payload jsonb; actor uuid:=auth.uid(); prior private.route_decisions%rowtype; src jsonb; j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_id is null or p_seconds is null or p_seconds not between 30 and 300 then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id for update;
  if found then
    select * into prior from private.route_decisions where id=p_id;
    if not found or (j.actor_id,j.workspace_id,prior.decision,prior.model,prior.source_id,prior.binding)
      is distinct from (actor,p_workspace,p_decision,p_model,p_source,p_binding) or not (
        exists(select from private.local_ai_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and model_route=p_route and expires_at>clock_timestamp()) or
        exists(select from private.gemini_chat_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and p_route is null and expires_at>clock_timestamp())) then
      raise exception 'Decision conflict' using errcode='23505'; end if;
  else
    if p_source is not null then
      src:=private.route_source(p_workspace,actor,p_source);
      if src is null or src->>'digest' is distinct from p_source_digest
        or (src->>'kind'='gemini_chat' and p_route is null) then
        raise exception 'Source changed' using errcode='42501'; end if;
    end if;
    if src->'budget' is not null then
      root:=(src->'budget'->>'root_id')::uuid;
      select * into strict t from private.route_roots where root_id=root for update;
      if t.revision is distinct from p_revision or t.hosted_limit is distinct from p_tree_limit
          or t.expires_at<=clock_timestamp() or t.revision>=16 then
        raise exception 'Preview expired' using errcode='40001'; end if;
    elsif p_revision is distinct from 0 then
      raise exception 'Source changed' using errcode='40001';
    end if;
    if p_route is null then
      payload:=private.hosted_objective_payload(p_prompt);
      hosted:=p_hosted_tokens;
      if payload is null or payload->>'root' is distinct from p_id::text
          or hosted is null or hosted<2 or payload->'aggregate_total_limit' is distinct from to_jsonb(hosted) then
        raise exception 'Missing root allocation' using errcode='42501'; end if;
      perform 1 from private.ai_gemini_owner_connections where user_id=actor and workspace_id=p_workspace for share;
      if p_evidence is null or not exists(select from jsonb_array_elements(private.route_models(p_workspace)) m
        where m->>'binding'=p_binding and m->>'model_id'=p_model and m->>'primary_model'='true') then
        raise exception 'Route changed' using errcode='42501'; end if;
      perform public.submit_authorized_gemini(p_id,p_workspace,p_prompt,p_maximum,p_model,true);
    else
      local_tokens:=p_maximum+768;
      if p_route->>'mode' is distinct from 'registered' or p_route->>'alias' is distinct from p_model
        or p_binding is not null or p_evidence is not null then
        raise exception 'Invalid deployment' using errcode='22023'; end if;
      perform private.submit_local_ai_run_impl(p_id,p_workspace,'team',p_prompt,p_maximum,null);
      update private.local_ai_runs set model_route=p_route where id=p_id and model_route is null;
      if not found then raise exception 'Deployment conflict' using errcode='23505'; end if;
    end if;
    update private.durable_jobs set deadline=least(deadline,created_at+make_interval(secs=>p_seconds))
      where id=p_id and state='queued' and actor_id=actor and workspace_id=p_workspace
        and created_at>=transaction_timestamp() returning * into j;
    if not found then raise exception 'Decision conflict' using errcode='23505'; end if;
    insert into private.route_decisions values(p_id,p_model,p_decision,p_binding,p_evidence,p_source,p_source_digest,true);
    if root=p_id then
      insert into private.route_roots(root_id,hosted_limit,expires_at)
        values(root,p_tree_limit,j.created_at+interval '1 hour');
    end if;
    update private.route_roots set revision=revision+1, hosted_reserved=hosted_reserved+hosted,
        local_output_reserved=local_output_reserved+local_tokens
      where root_id=root and revision=p_revision and revision<16 and expires_at>j.deadline
        and hosted<=hosted_limit-hosted_reserved and local_tokens<=5120-local_output_reserved
      returning * into t;
    if not found then raise exception 'Shared budget exhausted' using errcode='42501'; end if;
    insert into private.route_legs values(p_id,root,t.revision,hosted,local_tokens);
  end if;
  select b.* into t from private.route_legs l join private.route_roots b using(root_id) where l.id=p_id;
  return jsonb_build_object('budget',to_jsonb(t),'id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,'kind',j.kind,
    'state',j.state,'deadline',j.deadline,'decision',p_decision);
end $$;

revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer) to authenticated;
commit;

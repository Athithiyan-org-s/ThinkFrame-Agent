-- Exact, operator-registered offline training uses the existing durable queue
-- and compute intervals. It does not activate, promote or download a model.
-- Depends on012 resource receipts,013 restrictions,018 discovery and020
-- observability. Historical migrations and their recorded identities remain.
begin;

alter table private.durable_jobs drop constraint durable_jobs_kind_check;
alter table private.durable_jobs add constraint durable_jobs_kind_check check(kind in
  ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run',
   'local_chat','gemini_chat','local_speech','neural_media','model_training'));
alter table private.compute_intervals drop constraint compute_intervals_workload_check;
alter table private.compute_intervals add constraint compute_intervals_workload_check
  check(workload in ('local_chat','neural_media','model_training'));
drop trigger compute_tick on private.durable_jobs;
create trigger compute_tick after update of state,fence,lease_until,deadline on private.durable_jobs
  for each row when(old.state='running' and old.kind in ('local_chat','neural_media','model_training'))
  execute function private.compute_interval_tick();

alter table private.compute_listeners add column training_profile jsonb,
  add column training_profile_at timestamptz;
alter table private.compute_listeners add constraint training_listener_profile_bound check(
  training_profile is null or jsonb_typeof(training_profile)='object' and octet_length(training_profile::text)<=8192);

create table private.model_training_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  profile jsonb check(profile is null or jsonb_typeof(profile)='object' and octet_length(profile::text)<=8192),
  route jsonb not null check(octet_length(route::text)<=1024),
  profile_sha256 text not null check(profile_sha256 ~ '^[a-f0-9]{64}$'),
  registry_sha256 text not null check(registry_sha256 ~ '^[a-f0-9]{64}$'),
  decision_digest text not null check(decision_digest ~ '^[a-f0-9]{64}$'),
  retained_until timestamptz not null check(isfinite(retained_until)),
  dispatch_worker uuid,
  dispatch_fence bigint check(dispatch_fence between 1 and 9007199254740991),
  dispatched_at timestamptz,
  preparation jsonb check(preparation is null or jsonb_typeof(preparation)='object' and octet_length(preparation::text)<=2048),
  released_at timestamptz,
  receipt jsonb check(receipt is null or octet_length(receipt::text)<=8192),
  receipt_digest text check(receipt_digest ~ '^[a-f0-9]{64}$'),
  erase_requested_at timestamptz,
  erased_at timestamptz,
  check(num_nonnulls(dispatch_worker,dispatch_fence,dispatched_at) in (0,3)),
  check((preparation is null)=(dispatched_at is null)),
  check((receipt is null)=(receipt_digest is null)),
  check(released_at is null or dispatched_at is not null),
  check(erased_at is null or erase_requested_at is not null)
);
alter table private.model_training_runs enable row level security;
alter table private.model_training_runs force row level security;
revoke all on private.model_training_runs from public,anon,authenticated,service_role;
create index model_training_retained on private.model_training_runs(retained_until,id);
create index model_training_unreleased on private.model_training_runs(id)
  where dispatched_at is not null and released_at is null;

create function private.training_binding_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (new.id,new.route,new.profile_sha256,new.registry_sha256,new.decision_digest,new.retained_until)
      is distinct from (old.id,old.route,old.profile_sha256,old.registry_sha256,old.decision_digest,old.retained_until)
    or new.profile is distinct from old.profile and not(new.profile is null and new.erased_at is not null)
    or old.dispatched_at is not null and (new.dispatched_at,new.dispatch_worker,new.dispatch_fence,new.preparation)
      is distinct from (old.dispatched_at,old.dispatch_worker,old.dispatch_fence,old.preparation)
    or old.released_at is not null and new.released_at is distinct from old.released_at
    or old.receipt is not null and (new.receipt,new.receipt_digest) is distinct from (old.receipt,old.receipt_digest)
      and not(new.receipt is null and new.receipt_digest is null and new.erased_at is not null)
    or new.erased_at is not null and new.dispatched_at is not null and new.released_at is null
    or old.erased_at is not null and new is distinct from old then
    raise exception 'Training history is immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger training_binding_history before update on private.model_training_runs
  for each row execute function private.training_binding_immutable();
revoke all on function private.training_binding_immutable() from public,anon,authenticated,service_role;

create function private.training_actor_allowed(p_workspace uuid,p_actor uuid) returns boolean
language sql stable security definer set search_path='' as $body$
  select private.job_actor_allowed(p_workspace,p_actor) and exists(
    select 1 from public.workspace_members m where m.workspace_id=p_workspace and m.user_id=p_actor
      and m.status='active' and m.role in ('owner','admin') and not exists(
        select 1 from (select restrictions from private.job_denials where workspace_id=p_workspace
          order by revision desc limit 1) policy cross join lateral jsonb_array_elements(policy.restrictions) rule
        where rule->>'role'=m.role::text and rule->>'kind' in ('local_chat','model_training')))
$body$;

alter table private.job_denials drop constraint job_denials_restrictions_check;
alter table private.job_denials add constraint job_denials_restrictions_check
  check(jsonb_typeof(restrictions)='array' and jsonb_array_length(restrictions)<=33);
create or replace function private.role_admission_impl(w uuid,expected integer,denied jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; current_policy private.job_denials%rowtype;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=w and user_id=actor
    and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(w,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_limit_writes',true)='on',false);
  if expected is not null then
    if not editable then raise exception 'Forbidden' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(w::text,26));
  end if;
  select * into current_policy from private.job_denials where workspace_id=w order by revision desc limit 1;
  if expected is not null then
    if expected<>coalesce(current_policy.revision,0) then raise exception 'Policy changed' using errcode='23505'; end if;
    if jsonb_typeof(denied) is distinct from 'array' or jsonb_array_length(denied)>33
      or jsonb_array_length(denied)<>(select count(distinct x) from jsonb_array_elements(denied) x)
      or exists(select 1 from jsonb_array_elements(denied) x where jsonb_typeof(x)<>'object'
        or x-'role'-'kind'<>'{}'::jsonb or jsonb_typeof(x->'role') is distinct from 'string'
        or jsonb_typeof(x->'kind') is distinct from 'string' or x->>'role' not in ('admin','manager','member')
        or x->>'kind' not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run',
          'workflow_run','local_chat','gemini_chat','local_speech','neural_media','model_training')) then
      raise exception 'Invalid admission policy' using errcode='22023'; end if;
    insert into private.job_denials(workspace_id,revision,changed_by,restrictions)
      values(w,expected+1,actor,denied) returning * into current_policy;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,w,'execution.role_admission.changed',jsonb_build_object('revision',expected+1,'rules',jsonb_array_length(denied)));
  end if;
  return jsonb_build_object('workspace_id',w,'revision',coalesce(current_policy.revision,0),'can_edit',editable,
    'restrictions',coalesce(current_policy.restrictions,'[]'::jsonb),'history',
    (select coalesce(jsonb_agg(to_jsonb(p) order by p.revision desc),'[]'::jsonb) from (
      select revision,changed_by,changed_at,restrictions from private.job_denials where workspace_id=w
        order by revision desc limit 10) p));
end
$body$;

-- A new training kind is restricted by existing local/device feature flags;
-- no commercial plan, broad feature grant or unknown-kind bypass is created.
alter function private.entitlement_job_allowed(uuid,text,uuid,boolean) rename to entitlement_job_before_training;
revoke all on function private.entitlement_job_before_training(uuid,text,uuid,boolean)
  from public,anon,authenticated,service_role;
create function private.entitlement_job_allowed(p_workspace uuid,p_kind text,p_id uuid,p_claim boolean default false)
returns boolean language plpgsql stable security definer set search_path='' as $body$
declare route jsonb; policy jsonb;
begin
  if p_kind<>'model_training' then
    return private.entitlement_job_before_training(p_workspace,p_kind,p_id,p_claim); end if;
  if not private.workspace_feature_allowed(p_workspace,'local_inference') then return false; end if;
  select t.route into route from private.model_training_runs t where t.id=p_id;
  if route is not null and not private.workspace_feature_allowed(p_workspace,
      case when route->>'device'='cpu' then 'cpu_compute' else 'gpu_compute' end) then return false; end if;
  policy:=private.entitlement_subscription(p_workspace);
  if policy is not null and p_claim and private.entitlement_operation_slots(p_workspace,true)
    -case when exists(select 1 from private.durable_jobs where id=p_id and state='running') then 1 else 0 end
    >=(policy->'definition'->'limits'->>'concurrent_jobs')::integer then return false; end if;
  return true;
end
$body$;

-- Lost communication is not proof that a CUDA/CPU process has released its
-- device. Retain the existing allocation as an independent unresolved hold.
alter function private.compute_free(text,text,integer) rename to compute_free_before_training;
revoke all on function private.compute_free_before_training(text,text,integer) from public,anon,authenticated,service_role;
create function private.compute_free(device_id text,route_key text,capacity integer) returns boolean
language sql security definer set search_path='' as $body$
  select not exists(select 1 from private.model_training_runs t
    where t.route->>'device'=device_id and t.dispatched_at is not null and t.released_at is null)
    and private.compute_free_before_training(device_id,route_key,capacity)
$body$;

create function private.valid_training_profile(p jsonb) returns boolean
language plpgsql immutable set search_path='' as $body$
declare k text; device text:=p->>'device'; expiry timestamptz;
begin
  if jsonb_typeof(p) is distinct from 'object' or octet_length(p::text)>8192
    or p-array['schema','id','workspace_id','actor_id','model_id','model_revision','model_manifest_sha256',
      'dataset_sha256','dataset_manifest_sha256','resume_manifest_sha256','mode','labels','epochs','batch_size',
      'max_steps','max_seconds','last_blocks','save_resume_state','device','memory_mib','storage_bytes',
      'retention_hours','runtime','expires_at','review_reference','approved_for_training']<>'{}'::jsonb
    or not(p ?& array['schema','id','workspace_id','actor_id','model_id','model_revision','model_manifest_sha256',
      'dataset_sha256','dataset_manifest_sha256','resume_manifest_sha256','mode','labels','epochs','batch_size',
      'max_steps','max_seconds','last_blocks','save_resume_state','device','memory_mib','storage_bytes',
      'retention_hours','runtime','expires_at','review_reference','approved_for_training'])
    or p->>'schema' is distinct from 'thinkframe.training-profile.v1'
    or p->'approved_for_training' is distinct from 'true'::jsonb
    or jsonb_typeof(p->'save_resume_state') is distinct from 'boolean'
    or coalesce(p->>'model_id','') !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$'
    or coalesce(p->>'model_revision','') !~ '^[A-Za-z0-9._-]{1,80}$'
    or coalesce(p->>'mode','') not in ('classification','causal-lm')
    or coalesce(device,'') !~ '^(cpu|GPU-[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12})$'
    or device='GPU-00000000-0000-0000-0000-000000000000'
    or coalesce(p->>'review_reference','') !~ '^[^[:cntrl:]]{1,200}$'
    or coalesce(p->>'expires_at','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    or jsonb_typeof(p->'runtime') is distinct from 'object'
    or p->'runtime'-array['torch','transformers','safetensors']<>'{}'::jsonb
    or coalesce(p#>>'{runtime,torch}','') not in ('2.9.1','2.9.1+cpu','2.9.1+cu128')
    or p#>>'{runtime,transformers}' is distinct from '4.57.1'
    or p#>>'{runtime,safetensors}' is distinct from '0.6.2' then return false; end if;
  foreach k in array array['id','workspace_id','actor_id'] loop
    if jsonb_typeof(p->k) is distinct from 'string' or coalesce(p->>k,'')<>(p->>k)::uuid::text then return false; end if;
  end loop;
  foreach k in array array['model_manifest_sha256','dataset_sha256','dataset_manifest_sha256'] loop
    if coalesce(p->>k,'') !~ '^[a-f0-9]{64}$' then return false; end if;
  end loop;
  if p->'resume_manifest_sha256'<>'null'::jsonb and coalesce(p->>'resume_manifest_sha256','') !~ '^[a-f0-9]{64}$'
    then return false; end if;
  foreach k in array array['labels','epochs','batch_size','max_steps','max_seconds','memory_mib','storage_bytes','retention_hours'] loop
    if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'') !~ '^[0-9]{1,11}$' then return false; end if;
  end loop;
  if (p->>'labels')::integer not between 2 and 32 or (p->>'epochs')::integer not between 1 and 3
    or (p->>'batch_size')::integer not between 1 and 8 or (p->>'max_steps')::integer not between 1 and 15000
    or (p->>'max_seconds')::integer not between 30 and 7200 or (p->>'memory_mib')::integer not between 512 and 32768
    or (p->>'storage_bytes')::bigint not between 1048576 and 34359738368
    or (p->>'retention_hours')::integer not between 24 and 168
    or p->'last_blocks'<>'null'::jsonb and (jsonb_typeof(p->'last_blocks')<>'number'
      or coalesce(p->>'last_blocks','') !~ '^[1-8]$') then return false; end if;
  expiry:=(p->>'expires_at')::timestamptz;
  return isfinite(expiry);
exception when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then return false;
end
$body$;

create function private.training_route(p_profile jsonb,p_sha text,p_registry text) returns jsonb
language sql immutable set search_path='' as $body$
  select jsonb_build_object('mode','training','profile_sha256',p_sha,'registry_sha256',p_registry,
    'artifact_digest',p_profile->>'model_manifest_sha256','device',p_profile->>'device',
    'workspace_id',p_profile->>'workspace_id','actor_id',p_profile->>'actor_id')
$body$;

create function private.training_review(p_workspace uuid,p_actor uuid,p_id uuid,p_sha text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare l private.compute_listeners%rowtype; review jsonb; policy jsonb;
begin
  if not private.training_actor_allowed(p_workspace,p_actor) then raise exception 'Training administrator required' using errcode='42501'; end if;
  select * into l from private.compute_listeners where route->>'mode'='training' and route->>'profile_sha256'=p_sha
    and route->>'workspace_id'=p_workspace::text and route->>'actor_id'=p_actor::text
    and training_profile_at>clock_timestamp()-interval '45 seconds' and seen_at>clock_timestamp()-interval '45 seconds'
    and training_profile is not null order by seen_at desc limit 1;
  if not found or not private.valid_training_profile(l.training_profile)
    or (l.training_profile->>'expires_at')::timestamptz<=clock_timestamp()+make_interval(secs=>(l.training_profile->>'max_seconds')::integer+60)
    then raise exception 'Reviewed training profile unavailable' using errcode='42501'; end if;
  policy:=private.refresh_workspace_entitlements(p_workspace);
  if not private.entitlement_job_allowed(p_workspace,'model_training',p_id,false)
    or not private.workspace_feature_allowed(p_workspace,case when l.device='cpu' then 'cpu_compute' else 'gpu_compute' end)
    then raise exception 'Training restricted by workspace policy' using errcode='42501'; end if;
  review:=jsonb_build_object('schema','thinkframe.training-review.v1','job_id',p_id,'workspace_id',p_workspace,
    'actor_id',p_actor,'profile_sha256',p_sha,'registry_sha256',l.route->>'registry_sha256','profile',l.training_profile,
    'route',l.route,'policy_revision',policy->'revision','execution_authorized',false);
  return review||jsonb_build_object('decision_digest',private.graph_model_payload_digest(review));
end
$body$;

create function public.training_jobs(p_workspace uuid,p_action text,p_id uuid default null,
  p_profile text default null,p_decision text default null,p_consent boolean default false) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; t private.model_training_runs%rowtype;
  review jsonb; profiles jsonb; jobs jsonb; reused boolean:=false; deadline timestamptz;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('list','review','submit','read','cancel','erase')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase'))
    or (p_profile is not null)<>(p_action in ('review','submit'))
    or (p_decision is not null)<>(p_action='submit') then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action in ('submit','cancel','erase') then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,26));
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  end if;
  if p_action='submit' then
    select * into j from private.durable_jobs where id=p_id for update;
    if found then
      select * into t from private.model_training_runs where id=p_id;
      if (j.workspace_id,j.actor_id,j.kind) is distinct from (p_workspace,actor,'model_training')
        or t.id is null or t.profile_sha256 is distinct from p_profile or t.decision_digest is distinct from p_decision
        then raise exception 'Training idempotency conflict' using errcode='23505'; end if;
      reused:=true;
    else
      review:=private.training_review(p_workspace,actor,p_id,p_profile);
      if review->>'decision_digest' is distinct from p_decision then raise exception 'Training review changed' using errcode='40001'; end if;
      if exists(select 1 from private.durable_jobs q where q.workspace_id=p_workspace and q.actor_id=actor
          and q.kind='model_training' and q.state in ('queued','running','reconciliation_required'))
        or (select count(*) from private.durable_jobs q where q.workspace_id=p_workspace
          and q.kind='model_training' and q.state in ('queued','running','reconciliation_required'))>=2 then
        raise exception 'Training capacity reached' using errcode='22023'; end if;
      deadline:=least((review#>>'{profile,expires_at}')::timestamptz,
        clock_timestamp()+make_interval(secs=>(review#>>'{profile,max_seconds}')::integer+60));
      -- Longer explicit training deadlines are confined to this domain RPC.
      -- Existing generic enqueue/claim contracts remain unchanged.
      insert into private.durable_jobs(id,workspace_id,actor_id,kind,resource_id,deadline,max_attempts)
        values(p_id,p_workspace,actor,'model_training',p_id,deadline,2) returning * into j;
      insert into private.model_training_runs(id,profile,route,profile_sha256,registry_sha256,decision_digest,retained_until)
        values(p_id,review->'profile',review->'route',p_profile,review->>'registry_sha256',p_decision,
          clock_timestamp()+make_interval(hours=>(review#>>'{profile,retention_hours}')::integer));
      perform private.record_job_event(j,'TRAINING_AUTHORIZED');
    end if;
  elsif p_action='review' then
    review:=private.training_review(p_workspace,actor,p_id,p_profile);
  elsif p_action<>'list' then
    select q.* into j from private.durable_jobs q join private.model_training_runs r on r.id=q.id
      where q.id=p_id and q.workspace_id=p_workspace and q.actor_id=actor and q.kind='model_training' for update of q;
    if not found then raise exception 'Unavailable' using errcode='42501'; end if;
    if p_action='cancel' then perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_action='erase' then
      if j.state in ('queued','running') then raise exception 'Cancel training first' using errcode='23505'; end if;
      update private.model_training_runs set erase_requested_at=coalesce(erase_requested_at,clock_timestamp()) where id=p_id;
      update private.model_training_runs set profile=null,erased_at=coalesce(erased_at,clock_timestamp())
        where id=p_id and dispatched_at is null;
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('profile',l.training_profile,'profile_sha256',l.route->>'profile_sha256',
    'registry_sha256',l.route->>'registry_sha256','observed_at',l.training_profile_at,
    'capacity_available',private.compute_free(l.device,l.identity,1),'execution_authorized',false) order by l.seen_at desc),'[]'::jsonb)
    into profiles from (select distinct on(training_profile->>'id') * from private.compute_listeners where route->>'mode'='training'
      and route->>'workspace_id'=p_workspace::text and route->>'actor_id'=actor::text
      and private.training_actor_allowed(p_workspace,actor) and training_profile_at>clock_timestamp()-interval '45 seconds'
      and (training_profile->>'expires_at')::timestamptz>clock_timestamp() order by training_profile->>'id',seen_at desc limit 16) l;
  select coalesce(jsonb_agg(item_json order by item_json->>'created_at' desc),'[]'::jsonb) into jobs from (
    select jsonb_build_object('id',q.id,'workspace_id',q.workspace_id,'actor_id',q.actor_id,'state',q.state,
      'attempt',q.attempt,'fence',q.fence,'dispatch_fence',t.dispatch_fence,'created_at',q.created_at,'deadline',q.deadline,
      'cancel_requested',q.cancel_requested_at is not null,'error_code',q.error_code,'profile_sha256',t.profile_sha256,
      'registry_sha256',t.registry_sha256,'profile',case when t.retained_until>clock_timestamp() and t.erase_requested_at is null then t.profile end,
      'receipt',case when t.retained_until>clock_timestamp() and t.erase_requested_at is null then t.receipt end,
      'receipt_digest',t.receipt_digest,'retained_until',t.retained_until,'erase_requested_at',t.erase_requested_at,'erased_at',t.erased_at,
      'release_unconfirmed',t.dispatched_at is not null and t.released_at is null,
      'activated',false,'compute_intervals',coalesce((select jsonb_agg(jsonb_build_object('fence',i.fence,
        'device_class',i.device_class,'started',i.started,'reserved_until',i.reserved_until,'closed',i.closed,'outcome',i.outcome,
        'reserved_time_ms',i.entitlement_time_ceiling_ms) order by i.fence) from private.compute_intervals i where i.job_id=q.id),'[]'::jsonb)) as item_json
    from private.durable_jobs q join private.model_training_runs t on t.id=q.id
    where q.workspace_id=p_workspace and q.actor_id=actor and (p_action in ('list','review') or q.id=p_id)
    order by q.created_at desc limit 30) retained;
  return jsonb_build_object('schema','thinkframe.training.v1','workspace_id',p_workspace,'actor_id',actor,
    'action',p_action,'command_id',p_id,'profile_sha256',p_profile,'decision_digest',p_decision,'reused',reused,
    'review',review,'profiles',profiles,'jobs',jobs,'activated',false,
    'policy_mapping',jsonb_build_array('local_inference','cpu_compute_or_gpu_compute','workspace_job_and_time_limits'));
end
$body$;

create function public.claim_training_job(p_worker uuid,p_lease_seconds integer,p_registry text,p_profiles jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare entry jsonb; profile jsonb; selected_route jsonb; routes jsonb:='[]'; j private.durable_jobs%rowtype;
begin
  if auth.role() is distinct from 'service_role' or p_worker is null or p_lease_seconds is null or p_lease_seconds not between 3 and 60
    or coalesce(p_registry,'') !~ '^[a-f0-9]{64}$' or jsonb_typeof(p_profiles) is distinct from 'array'
    or jsonb_array_length(p_profiles) not between 1 and 16 then raise exception 'Invalid training worker' using errcode='42501'; end if;
  if (select count(distinct item#>>'{profile,id}') from jsonb_array_elements(p_profiles) item)<>jsonb_array_length(p_profiles)
    or (select count(distinct item->>'sha256') from jsonb_array_elements(p_profiles) item)<>jsonb_array_length(p_profiles)
    then raise exception 'Duplicate training profiles' using errcode='22023'; end if;
  perform private.reap_durable_jobs_impl(20);
  update private.model_training_runs t set profile=null,erase_requested_at=coalesce(erase_requested_at,clock_timestamp()),
    erased_at=coalesce(erased_at,clock_timestamp()) where t.id in (
      select r.id from private.model_training_runs r join private.durable_jobs q on q.id=r.id
        where r.registry_sha256=p_registry and r.dispatched_at is null and r.retained_until<=clock_timestamp()
          and q.state not in ('queued','running') and r.erased_at is null order by r.retained_until limit 16);
  for entry in select value from jsonb_array_elements(p_profiles) order by value#>>'{profile,device}',value->>'sha256' loop
    profile:=entry->'profile';
    if entry-array['sha256','profile']<>'{}'::jsonb or coalesce(entry->>'sha256','') !~ '^[a-f0-9]{64}$'
      or not private.valid_training_profile(profile) or private.graph_model_payload_digest(profile) is distinct from entry->>'sha256'
      then raise exception 'Invalid registered training profile' using errcode='22023'; end if;
    if (profile->>'expires_at')::timestamptz<=clock_timestamp() then continue; end if;
    selected_route:=private.training_route(profile,entry->>'sha256',p_registry);
    if private.compute_admit(selected_route,array[(profile->>'workspace_id')::uuid],1) then
      routes:=routes||jsonb_build_array(selected_route); end if;
    -- Use an exact route comparison, independent from the return value of
    -- compute_admit (which may report an occupied device after refreshing it).
    update private.compute_listeners l set training_profile=profile,training_profile_at=clock_timestamp()
      where l.identity=encode(sha256(convert_to(selected_route::text,'UTF8')),'hex') and l.route=selected_route;
  end loop;
  select q.* into j from private.durable_jobs q join private.model_training_runs t on t.id=q.id
    where q.kind='model_training' and q.state='queued' and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp()+interval '30 seconds' and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and t.dispatched_at is null and t.erased_at is null and t.erase_requested_at is null
      and t.retained_until>clock_timestamp() and t.route in(select value from jsonb_array_elements(routes))
      and (t.profile->>'expires_at')::timestamptz>clock_timestamp()
      and private.training_actor_allowed(q.workspace_id,q.actor_id)
      and private.entitlement_job_allowed(q.workspace_id,q.kind,q.id,true)
      and private.entitlement_compute_allowed(q.workspace_id,t.route->>'device',q.deadline)
    order by q.available_at,q.created_at,q.id limit 1 for update of q skip locked;
  if not found then return null; end if;
  perform private.refresh_workspace_entitlements(j.workspace_id);
  update private.durable_jobs set state='running',worker_id=p_worker,attempt=attempt+1,fence=fence+1,
    lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),heartbeat_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  select t.route into selected_route from private.model_training_runs t where t.id=j.id;
  return private.compute_record(private.job_projection(j),selected_route);
end
$body$;

create function public.training_context(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch boolean default false,p_preparation jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; t private.model_training_runs%rowtype; preview jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id and kind='model_training' for update;
  select * into t from private.model_training_runs where id=p_id for update;
  if p_dispatch is null or p_fence is null or j.id is null or t.id is null or j.state<>'running' or j.worker_id is distinct from p_worker or j.fence<>p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp() or j.cancel_requested_at is not null
    or t.profile is null or t.erase_requested_at is not null or t.retained_until<=clock_timestamp()
    or (t.profile->>'expires_at')::timestamptz<=clock_timestamp()
    or not private.training_actor_allowed(j.workspace_id,j.actor_id) then return null; end if;
  preview:=jsonb_build_object('schema','thinkframe.training-dispatch.v1','job_id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
    'fence',p_fence,'profile_sha256',t.profile_sha256,'registry_sha256',t.registry_sha256,'profile',t.profile,
    'deadline',j.deadline,'retained_until',t.retained_until,'decision_digest',t.decision_digest,
    'dispatch_authorized',false,'preparation',null);
  if p_dispatch then
    if t.dispatched_at is not null or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence)
      or not exists(select 1 from private.compute_allocations a where a.job_id=p_id and a.fence=p_fence
        and a.device=t.route->>'device') then return null; end if;
    if jsonb_typeof(p_preparation) is distinct from 'object' or octet_length(p_preparation::text)>2048
      or p_preparation-array['schema','job_id','workspace_id','actor_id','fence','profile_sha256','registry_sha256',
        'decision_digest','dispatch_sha256','preparation_id','supervisor_id','prepared_at']<>'{}'::jsonb
      or not(p_preparation ?& array['schema','job_id','workspace_id','actor_id','fence','profile_sha256','registry_sha256',
        'decision_digest','dispatch_sha256','preparation_id','supervisor_id','prepared_at'])
      or p_preparation->>'schema' is distinct from 'thinkframe.training-preparation.v1'
      or p_preparation->>'job_id' is distinct from p_id::text or p_preparation->>'workspace_id' is distinct from j.workspace_id::text
      or p_preparation->>'actor_id' is distinct from j.actor_id::text or p_preparation->'fence' is distinct from to_jsonb(p_fence)
      or p_preparation->>'profile_sha256' is distinct from t.profile_sha256
      or p_preparation->>'registry_sha256' is distinct from t.registry_sha256
      or p_preparation->>'decision_digest' is distinct from t.decision_digest
      or p_preparation->>'dispatch_sha256' is distinct from private.graph_model_payload_digest(preview)
      or coalesce(p_preparation->>'preparation_id','') !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
      or coalesce(p_preparation->>'supervisor_id','') !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
      or jsonb_typeof(p_preparation->'prepared_at') is distinct from 'string'
      or not isfinite((p_preparation->>'prepared_at')::timestamptz)
      or (p_preparation->>'prepared_at')::timestamptz not between clock_timestamp()-interval '60 seconds' and clock_timestamp()+interval '5 seconds'
      then raise exception 'Durable training preparation required' using errcode='22023'; end if;
    update private.model_training_runs set dispatched_at=clock_timestamp(),dispatch_worker=p_worker,dispatch_fence=p_fence,
      preparation=p_preparation where id=p_id;
    update private.durable_jobs set effect_started_at=clock_timestamp(),updated_at=clock_timestamp() where id=p_id returning * into j;
    perform private.record_job_event(j,'TRAINING_DISPATCHED');
  elsif t.dispatched_at is not null or p_preparation is not null then return null;
  end if;
  return preview||jsonb_build_object('dispatch_authorized',p_dispatch,'preparation',p_preparation);
end
$body$;

alter function private.heartbeat_durable_job_impl(uuid,uuid,bigint,integer) rename to heartbeat_before_training;
revoke all on function private.heartbeat_before_training(uuid,uuid,bigint,integer) from public,anon,authenticated,service_role;
create function private.heartbeat_durable_job_impl(p_id uuid,p_worker uuid,p_fence bigint,p_lease_seconds integer)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id and kind='model_training';
  if found and not private.training_actor_allowed(j.workspace_id,j.actor_id) then return 'LOST'; end if;
  return private.heartbeat_before_training(p_id,p_worker,p_fence,p_lease_seconds);
end
$body$;
create or replace function public.heartbeat_durable_job(p_id uuid,p_worker uuid,p_fence bigint,p_lease_seconds integer)
returns text language sql security invoker set search_path='' as $body$
  select private.heartbeat_durable_job_impl(p_id,p_worker,p_fence,p_lease_seconds)
$body$;

create function public.settle_training_receipt(p_id uuid,p_fence bigint,p_receipt jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; t private.model_training_runs%rowtype; digest text; new_state text; outcome text; item jsonb; key text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id and kind='model_training' for update;
  select * into t from private.model_training_runs where id=p_id for update;
  if j.id is null or t.id is null or t.dispatched_at is null or t.dispatch_fence is distinct from p_fence
    or j.fence is distinct from p_fence or t.erased_at is not null
    then raise exception 'Training receipt fence changed' using errcode='42501'; end if;
  digest:=private.graph_model_payload_digest(p_receipt);
  if t.receipt is not null then
    if t.receipt is distinct from p_receipt then raise exception 'Training receipt conflict' using errcode='23505'; end if;
    return jsonb_build_object('id',p_id,'fence',p_fence,'state',j.state,'receipt_digest',t.receipt_digest,'reused',true);
  end if;
  outcome:=p_receipt->>'outcome';
  if jsonb_typeof(p_receipt) is distinct from 'object' or octet_length(p_receipt::text)>8192
    or p_receipt-array['schema','job_id','fence','workspace_id','actor_id','profile_sha256','registry_sha256','device',
      'outcome','started_at','finished_at','elapsed_ms','child_cpu_ms','storage_bytes','process_reaped','training_manifest_sha256','checkpoints','activated']<>'{}'::jsonb
    or not(p_receipt ?& array['schema','job_id','fence','workspace_id','actor_id','profile_sha256','registry_sha256','device',
      'outcome','started_at','finished_at','elapsed_ms','child_cpu_ms','storage_bytes','process_reaped','training_manifest_sha256','checkpoints','activated'])
    or p_receipt->>'schema' is distinct from 'thinkframe.training-receipt.v1'
    or p_receipt->>'job_id' is distinct from p_id::text or p_receipt->>'fence' is distinct from p_fence::text
    or p_receipt->>'workspace_id' is distinct from j.workspace_id::text or p_receipt->>'actor_id' is distinct from j.actor_id::text
    or p_receipt->>'profile_sha256' is distinct from t.profile_sha256 or p_receipt->>'registry_sha256' is distinct from t.registry_sha256
    or p_receipt->>'device' is distinct from t.route->>'device' or p_receipt->'process_reaped' is distinct from 'true'::jsonb
    or p_receipt->'activated' is distinct from 'false'::jsonb
    or outcome is null or outcome not in ('succeeded','failed','interrupted','cancelled','storage_limit','deadline_exceeded','not_started')
    or (p_receipt->>'elapsed_ms')::bigint not between 0 and 7260000
    or (p_receipt->>'child_cpu_ms')::bigint not between 0 and 58080000
    or (p_receipt->>'storage_bytes')::bigint not between 0 and 34376515584
    or (p_receipt->>'finished_at')::timestamptz<(p_receipt->>'started_at')::timestamptz
    or (p_receipt->>'started_at')::timestamptz<t.dispatched_at-interval '5 seconds'
    or (p_receipt->>'finished_at')::timestamptz>clock_timestamp()
    or jsonb_typeof(p_receipt->'checkpoints') is distinct from 'array' or jsonb_array_length(p_receipt->'checkpoints')>3
    or (outcome='succeeded')<>(coalesce(p_receipt->>'training_manifest_sha256','') ~ '^[a-f0-9]{64}$')
    or outcome<>'succeeded' and p_receipt->'training_manifest_sha256' is distinct from 'null'::jsonb
    or outcome='succeeded' and ((p_receipt->>'finished_at')::timestamptz>j.deadline
      or p_receipt->'storage_bytes'='null'::jsonb or (p_receipt->>'storage_bytes')::bigint>(t.profile->>'storage_bytes')::bigint)
    then raise exception 'Invalid training receipt' using errcode='22023'; end if;
  foreach key in array array['fence','elapsed_ms','child_cpu_ms','storage_bytes'] loop
    if key='storage_bytes' and p_receipt->key='null'::jsonb and outcome<>'succeeded' then continue; end if;
    if jsonb_typeof(p_receipt->key) is distinct from 'number' or coalesce(p_receipt->>key,'') !~ '^[0-9]{1,16}$'
      then raise exception 'Invalid training receipt quantity' using errcode='22023'; end if;
  end loop;
  foreach key in array array['started_at','finished_at'] loop
    if jsonb_typeof(p_receipt->key) is distinct from 'string' or not isfinite((p_receipt->>key)::timestamptz)
      then raise exception 'Invalid training receipt time' using errcode='22023'; end if;
  end loop;
  for item in select value from jsonb_array_elements(p_receipt->'checkpoints') loop
    if jsonb_typeof(item) is distinct from 'object' or item-array['epoch','steps','manifest_sha256','resumable']<>'{}'::jsonb
      or coalesce(item->>'epoch','') !~ '^[1-3]$' or coalesce(item->>'steps','') !~ '^[0-9]{1,5}$'
      or jsonb_typeof(item->'epoch') is distinct from 'number' or jsonb_typeof(item->'steps') is distinct from 'number'
      or (item->>'steps')::integer not between 1 and 15000
      or coalesce(item->>'manifest_sha256','') !~ '^[a-f0-9]{64}$' or jsonb_typeof(item->'resumable') is distinct from 'boolean'
      then raise exception 'Invalid training checkpoint receipt' using errcode='22023'; end if;
  end loop;
  if (select count(distinct checkpoint_entry->>'epoch') from jsonb_array_elements(p_receipt->'checkpoints') checkpoint_entry)
      <>jsonb_array_length(p_receipt->'checkpoints') then raise exception 'Duplicate training checkpoint' using errcode='22023'; end if;
  new_state:=case when j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id)
    then 'cancelled' when outcome='succeeded' then 'succeeded' else 'failed' end;
  -- A process-reaping receipt can reconcile the original dispatch after its
  -- lease was lost. It never creates a replacement attempt or new execution.
  update private.model_training_runs set receipt=p_receipt,receipt_digest=digest,released_at=clock_timestamp() where id=p_id;
  update private.durable_jobs set state=new_state,worker_id=null,lease_until=null,heartbeat_at=null,
    finished_at=clock_timestamp(),updated_at=clock_timestamp(),
    result=case when new_state='succeeded' then jsonb_build_object('receipt_digest',digest,'training_manifest_sha256',
      p_receipt->>'training_manifest_sha256','activated',false) end,
    error_code=case when new_state='succeeded' then null when new_state='cancelled' then 'CANCELLED' else 'TRAINING_'||upper(outcome) end
    where id=p_id returning * into j;
  perform private.record_job_event(j,'TRAINING_RECEIPT_RECONCILED');
  return jsonb_build_object('id',p_id,'fence',p_fence,'state',j.state,'receipt_digest',digest,'reused',false);
end
$body$;

create function public.training_reconciliation(p_registry text,p_profiles text[]) returns jsonb
language plpgsql security definer set search_path='' as $body$
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_registry,'') !~ '^[a-f0-9]{64}$'
    or p_profiles is null or cardinality(p_profiles) not between 1 and 16 or array_position(p_profiles,null) is not null
    then raise exception 'Forbidden' using errcode='42501'; end if;
  perform private.reap_durable_jobs_impl(20);
  update private.model_training_runs t set profile=null,erase_requested_at=coalesce(erase_requested_at,clock_timestamp()),
    erased_at=coalesce(erased_at,clock_timestamp()) where t.id in (
      select r.id from private.model_training_runs r join private.durable_jobs q on q.id=r.id
        where r.registry_sha256=p_registry and r.profile_sha256=any(p_profiles) and r.dispatched_at is null
          and r.retained_until<=clock_timestamp() and q.state not in ('queued','running') and r.erased_at is null
        order by r.retained_until limit 16);
  return coalesce((select jsonb_agg(item_json) from (
    select jsonb_build_object('id',q.id,'fence',t.dispatch_fence,'workspace_id',q.workspace_id,'actor_id',q.actor_id,
      'profile_sha256',t.profile_sha256,'registry_sha256',t.registry_sha256,'decision_digest',t.decision_digest,
      'erase',t.erase_requested_at is not null or t.retained_until<=clock_timestamp(),
      'release_unconfirmed',t.dispatched_at is not null and t.released_at is null,
      'dispatch',jsonb_build_object('schema','thinkframe.training-dispatch.v1','job_id',q.id,'workspace_id',q.workspace_id,
        'actor_id',q.actor_id,'fence',t.dispatch_fence,'profile_sha256',t.profile_sha256,'registry_sha256',t.registry_sha256,
        'profile',t.profile,'deadline',q.deadline,'retained_until',t.retained_until,'decision_digest',t.decision_digest,
        'dispatch_authorized',true,'preparation',t.preparation)) as item_json
    from private.model_training_runs t join private.durable_jobs q on q.id=t.id
    where t.registry_sha256=p_registry and t.profile_sha256=any(p_profiles) and t.erased_at is null
      and t.dispatched_at is not null and (t.released_at is null and (q.state<>'running' or q.lease_until<=clock_timestamp())
        or t.released_at is not null and (t.erase_requested_at is not null or t.retained_until<=clock_timestamp()))
    order by t.retained_until,q.created_at limit 16) candidates),'[]'::jsonb);
end
$body$;

create function public.erase_training_receipt(p_id uuid,p_fence bigint,p_decision text) returns boolean
language plpgsql security definer set search_path='' as $body$
declare t private.model_training_runs%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into t from private.model_training_runs where id=p_id for update;
  if t.id is null or t.dispatch_fence is distinct from p_fence or t.decision_digest is distinct from p_decision
    or t.released_at is null or t.erase_requested_at is null and t.retained_until>clock_timestamp() then return false; end if;
  update private.model_training_runs set profile=null,receipt=null,receipt_digest=null,
    erase_requested_at=coalesce(erase_requested_at,clock_timestamp()),erased_at=coalesce(erased_at,clock_timestamp()) where id=p_id;
  update private.durable_jobs set result=null where id=p_id;
  return true;
end
$body$;

-- Training discovery is a separate scoped view. Its process holds still
-- reduce available capacity for every existing inference/media listener.
alter function public.compute_availability(uuid) rename to compute_availability_before_training;
alter function public.compute_availability_before_training(uuid) set schema private;
revoke all on function private.compute_availability_before_training(uuid) from public,anon,authenticated,service_role;
create function public.compute_availability(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare report jsonb; denied jsonb;
begin
  report:=private.compute_availability_before_training(p_workspace);
  denied:=report->'denied';
  if (not private.training_actor_allowed(p_workspace,auth.uid())
      or not private.workspace_feature_allowed(p_workspace,'local_inference')) and not(denied ? 'model_training') then
    denied:=denied||jsonb_build_array('model_training'); end if;
  return report||jsonb_build_object('denied',denied,'listeners',coalesce((select jsonb_agg(item) from jsonb_array_elements(report->'listeners') item
    where item#>>'{route,mode}' is distinct from 'training'),'[]'::jsonb));
end
$body$;

alter function public.worker_pressure(text) rename to worker_pressure_before_training;
alter function public.worker_pressure_before_training(text) set schema private;
revoke all on function private.worker_pressure_before_training(text) from public,anon,authenticated,service_role;
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare stamp timestamptz:=statement_timestamp(); gauges jsonb;
begin
  if p_kind is distinct from 'model_training' then return private.worker_pressure_before_training(p_kind); end if;
  select jsonb_build_object('ready',count(*) filter(where state='queued' and available_at<=stamp and deadline>stamp and cancel_requested_at is null),
    'delayed',count(*) filter(where state='queued' and available_at>stamp and deadline>stamp and cancel_requested_at is null),
    'oldest_seconds',coalesce(floor(extract(epoch from stamp-min(available_at) filter(where state='queued' and available_at<=stamp and deadline>stamp)))::bigint,0),
    'leased',count(*) filter(where state='running' and lease_until>stamp),'expired',count(*) filter(where state='running' and lease_until<=stamp),
    'reconciliation',count(*) filter(where state='reconciliation_required'),'cancelling',count(*) filter(where state in ('queued','running') and cancel_requested_at is not null))
    into gauges from private.durable_jobs where kind=p_kind and state in ('queued','running','reconciliation_required');
  return gauges||(select jsonb_build_object('cpu_leases',count(*) filter(where t.route->>'device'='cpu'),
    'gpu_leases',count(*) filter(where t.route->>'device'<>'cpu'),
    'gpu_devices_in_use',count(distinct t.route->>'device') filter(where t.route->>'device'<>'cpu'))
    from private.model_training_runs t join private.durable_jobs q on q.id=t.id
    where q.state='running' and q.lease_until>stamp or t.dispatched_at is not null and t.released_at is null)
    ||(select jsonb_build_object('cpu_routes',count(*) filter(where device='cpu'),'gpu_routes',count(*) filter(where device<>'cpu'))
      from private.compute_listeners where route->>'mode'='training' and training_profile_at>stamp-interval '45 seconds');
end
$body$;

revoke all on function private.training_actor_allowed(uuid,uuid),private.entitlement_job_allowed(uuid,text,uuid,boolean),
  private.compute_free(text,text,integer),private.valid_training_profile(jsonb),private.training_route(jsonb,text,text),
  private.training_review(uuid,uuid,uuid,text),public.training_jobs(uuid,text,uuid,text,text,boolean),
  public.claim_training_job(uuid,integer,text,jsonb),public.training_context(uuid,uuid,bigint,boolean,jsonb),
  public.settle_training_receipt(uuid,bigint,jsonb),public.training_reconciliation(text,text[]),
  public.erase_training_receipt(uuid,bigint,text),public.compute_availability(uuid),public.worker_pressure(text),
  private.heartbeat_durable_job_impl(uuid,uuid,bigint,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.training_jobs(uuid,text,uuid,text,text,boolean),public.compute_availability(uuid) to authenticated;
grant execute on function public.claim_training_job(uuid,integer,text,jsonb),public.training_context(uuid,uuid,bigint,boolean,jsonb),
  public.settle_training_receipt(uuid,bigint,jsonb),public.training_reconciliation(text,text[]),
  public.erase_training_receipt(uuid,bigint,text),public.worker_pressure(text),
  private.heartbeat_durable_job_impl(uuid,uuid,bigint,integer) to service_role;
commit;

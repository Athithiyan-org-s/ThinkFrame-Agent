-- Unit 094: independent CPU reservation and speech-supervisor evidence.
begin;
create table private.neural_delegated_speech_holds (
  dispatch_id uuid primary key references private.neural_compute_holds(dispatch_id),
  invocation_id uuid not null unique,
  job_id uuid not null,
  fence bigint not null,
  binding jsonb,
  opened_at timestamptz not null default clock_timestamp(),
  released_at timestamptz,
  receipt_id uuid unique,
  receipt_body text check(octet_length(receipt_body)<=12000),
  signature text check(signature~'^[a-f0-9]{64}$'),
  check((receipt_id is null)=(receipt_body is null) and (receipt_id is null)=(signature is null)),
  check((released_at is null)=(receipt_id is null))
);
alter table private.neural_delegated_speech_holds enable row level security;
alter table private.neural_delegated_speech_holds force row level security;
revoke all on private.neural_delegated_speech_holds from public,anon,authenticated,service_role;
create index neural_delegated_cpu_unresolved on private.neural_delegated_speech_holds(opened_at)
  where released_at is null;
-- Historical ambiguous delegated attempts have no independent admission
-- proof. Retain CPU conservatively; no fabricated binding or receipt.
insert into private.neural_delegated_speech_holds(dispatch_id,invocation_id,job_id,fence,opened_at)
select h.dispatch_id,gen_random_uuid(),h.job_id,h.fence,h.opened_at
from private.neural_compute_holds h
left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
left join private.neural_media n on n.id=h.job_id
left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
where h.released_at is null
  and coalesce(r.binding#>>'{route,family}',a.route->>'family',n.route->>'family')
    in ('speech-caption-srt','speech-caption-vtt','video-understanding');

create function private.neural_speech_key() returns bytea
language plpgsql security definer set search_path='' as $body$
declare secret text; n integer;
begin
  select count(*),min(decrypted_secret) into n,secret from vault.decrypted_secrets
    where name='thinkframe_speech_supervisor_receipt';
  if n<>1 or secret is null or secret!~'^[a-f0-9]{64}$' then
    raise exception 'Speech supervisor verification unavailable' using errcode='42501'; end if;
  if decode(secret,'hex')=private.neural_supervisor_key() then
    raise exception 'Independent speech authority required' using errcode='42501'; end if;
  return decode(secret,'hex');
end
$body$;
revoke all on function private.neural_speech_key() from public,anon,authenticated,service_role;

alter function private.compute_free(text,text,integer) rename to compute_free_before_delegated_speech;
create function private.compute_free(device_id text,route_key text,capacity integer)
returns boolean language sql security definer set search_path='' as $body$
  select (device_id<>'cpu' or not exists(select 1 from private.neural_delegated_speech_holds where released_at is null))
    and private.compute_free_before_delegated_speech(device_id,route_key,capacity)
$body$;
revoke all on function private.compute_free(text,text,integer),private.compute_free_before_delegated_speech(text,text,integer)
  from public,anon,authenticated,service_role;

create function private.bind_neural_speech(b jsonb,p_input_sha text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare route jsonb; family text; dispatch uuid; invocation uuid:=gen_random_uuid(); speech jsonb;
begin
  if b is null then return null; end if;
  route:=b->'route'; family:=route->>'family';
  if family not in ('speech-caption-srt','speech-caption-vtt','video-understanding') then return b; end if;
  dispatch:=(b->>'dispatch_id')::uuid;
  if coalesce(p_input_sha,'')!~'^[a-f0-9]{64}$'
    or (b#>>'{allocation,checkpoint,input_sha256}' is not null
        and b#>>'{allocation,checkpoint,input_sha256}' is distinct from p_input_sha)
    or not pg_try_advisory_xact_lock(hashtextextended('cpu',3901)) then
    raise exception 'Delegated CPU dispatch unavailable' using errcode='42501'; end if;
  if exists(select 1 from private.neural_delegated_speech_holds where released_at is null)
    or exists(select 1 from private.neural_compute_holds h where h.device='cpu' and h.released_at is null
       and h.dispatch_id<>dispatch)
    or exists(select 1 from private.compute_allocations c join private.durable_jobs j on j.id=c.job_id and j.fence=c.fence
       where c.device='cpu' and c.job_id<>(b->>'job_id')::uuid and j.state='running' and j.lease_until>clock_timestamp())
    or exists(select 1 from private.durable_jobs j where j.kind='local_speech' and j.state='running') then
    raise exception 'Delegated CPU capacity unavailable' using errcode='42501'; end if;
  speech:=jsonb_build_object('invocation_id',invocation,'device','cpu',
    'model',case when family='video-understanding' then route->>'speech_model' else route->>'model' end,
    'revision',case when family='video-understanding' then route->>'speech_revision' else route->>'revision' end,
    'digest',case when family='video-understanding' then route->>'speech_digest' else route->>'digest' end,
    'source_sha256',p_input_sha,
    'derived_pcm',coalesce(b#>>'{allocation,checkpoint,contract_schema}'='thinkframe.neural-video-intervals.v1',false),
    'key_id',encode(sha256(private.neural_speech_key()),'hex'));
  b:=jsonb_set(b,'{allocation,speech}',speech,true);
  insert into private.neural_delegated_speech_holds(dispatch_id,invocation_id,job_id,fence,binding)
    values(dispatch,invocation,(b->>'job_id')::uuid,(b->>'fence')::bigint,b);
  update private.neural_supervisor_releases set binding=b where dispatch_id=dispatch and receipt_id is null;
  if not found then raise exception 'Delegated binding changed' using errcode='23505'; end if;
  return b;
end
$body$;
revoke all on function private.bind_neural_speech(jsonb,text) from public,anon,authenticated,service_role;

create function public.prepare_neural_bound_release(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid,
  p_request_sha text,p_input_sha text,p_checkpoint boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare b jsonb;
begin
  if auth.role() is distinct from 'service_role' or p_checkpoint is null then
    raise exception 'Service role required' using errcode='42501'; end if;
  if p_checkpoint then
    b:=public.prepare_neural_checkpoint_release(p_id,p_worker,p_fence,p_dispatch,p_request_sha);
  else
    b:=public.prepare_neural_supervisor_release(p_id,p_worker,p_fence,p_dispatch);
  end if;
  if b is null or b->>'request_sha256' is distinct from p_request_sha then return null; end if;
  return private.bind_neural_speech(b,p_input_sha);
end
$body$;
revoke all on function public.prepare_neural_checkpoint_release(uuid,uuid,bigint,uuid,text),
  public.prepare_neural_supervisor_release(uuid,uuid,bigint,uuid),
  public.prepare_neural_bound_release(uuid,uuid,bigint,uuid,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.prepare_neural_bound_release(uuid,uuid,bigint,uuid,text,text,boolean) to service_role;

-- A primary release can free its own device, but only when a separately
-- retained CPU hold exists. Legacy ambiguous delegated attempts stay held.
create function private.release_neural_primary_with_speech() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if old.receipt_id is null and new.receipt_id is not null and exists(
      select 1 from private.neural_delegated_speech_holds d where d.dispatch_id=new.dispatch_id
        and d.binding=new.binding) then
    update private.neural_compute_holds set released_at=greatest(opened_at,new.received_at)
      where dispatch_id=new.dispatch_id and released_at is null;
  end if;
  return new;
end
$body$;
revoke all on function private.release_neural_primary_with_speech() from public,anon,authenticated,service_role;
create trigger neural_primary_with_speech after update of receipt_id on private.neural_supervisor_releases
  for each row execute function private.release_neural_primary_with_speech();

create function public.record_neural_speech_release(p_body text,p_signature text)
returns text language plpgsql security definer set search_path='' as $body$
declare body jsonb; d private.neural_delegated_speech_holds%rowtype; k bytea;
  issued timestamptz; rid uuid; generation uuid; outcome text; input_sha text;
begin
  if auth.role() is distinct from 'service_role' or p_body is null or octet_length(p_body)>12000
    or coalesce(p_signature,'')!~'^[a-f0-9]{64}$' then
    raise exception 'Invalid speech receipt' using errcode='42501'; end if;
  body:=p_body::jsonb;
  if body->>'schema' is distinct from 'thinkframe.delegated-speech-release.v1' then
    raise exception 'Invalid speech receipt' using errcode='42501'; end if;
  -- Primary proof must exist before CPU settlement, including no-start seals.
  perform 1 from private.neural_supervisor_releases r
    where r.dispatch_id=(body#>>'{binding,dispatch_id}')::uuid
      and r.binding=body->'binding' and r.receipt_id is not null for update;
  if not found then raise exception 'Primary process release unavailable' using errcode='42501'; end if;
  select * into d from private.neural_delegated_speech_holds
    where dispatch_id=(body#>>'{binding,dispatch_id}')::uuid for update;
  if not found or d.binding is null or d.binding is distinct from body->'binding' then
    raise exception 'Delegated speech binding changed' using errcode='42501'; end if;
  if d.receipt_id is not null then
    if d.receipt_body=p_body and d.signature=p_signature then return 'ALREADY_RECORDED'; end if;
    raise exception 'Conflicting speech receipt' using errcode='23505'; end if;
  k:=private.neural_speech_key();
  if d.binding#>>'{allocation,speech,key_id}' is distinct from encode(sha256(k),'hex')
    or sha256(decode(p_signature,'hex')) is distinct from
      sha256(extensions.hmac(convert_to('thinkframe-delegated-speech-release-v1'||chr(10)||p_body,'UTF8'),k,'sha256'))
  then raise exception 'Speech receipt authentication failed' using errcode='42501'; end if;
  rid:=(body->>'receipt_id')::uuid; generation:=(body->>'supervisor_generation')::uuid;
  issued:=to_timestamp((body->>'issued_at_ms')::bigint/1000.0);
  outcome:=body->>'outcome'; input_sha:=body->>'input_sha256';
  if rid is null or generation is null or issued is null or issued<d.opened_at-interval '1 millisecond'
    or issued>clock_timestamp()+interval '5 seconds' or outcome is null
    or outcome not in ('completed','stopped_without_output','not_started')
    or (outcome='not_started' and (input_sha is not null or body->>'output_sha256' is not null))
    or (outcome<>'not_started' and (coalesce(input_sha,'')!~'^[a-f0-9]{64}$'
      or (d.binding#>>'{allocation,speech,derived_pcm}'='false'
        and input_sha is distinct from d.binding#>>'{allocation,speech,source_sha256}')
      or body->'process_group_reaped' is distinct from 'true'::jsonb))
    or (outcome='completed' and coalesce(body->>'output_sha256','')!~'^[a-f0-9]{64}$')
    or (outcome='stopped_without_output' and body->>'output_sha256' is not null) then
    raise exception 'Invalid delegated speech evidence' using errcode='42501'; end if;
  update private.neural_delegated_speech_holds set receipt_id=rid,receipt_body=p_body,signature=p_signature,
    released_at=greatest(opened_at,issued) where dispatch_id=d.dispatch_id;
  return 'RECORDED';
end
$body$;
revoke all on function public.record_neural_speech_release(text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_neural_speech_release(text,text) to service_role;

create function private.neural_delegated_publication_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare dispatch uuid; proof jsonb; family text; route jsonb; document jsonb;
begin
  if tg_table_name='neural_invocation_attempts' then
    if new.state<>'settled' or old.state='settled' then return new; end if;
    dispatch:=new.dispatch_id;
  else
    if new.state<>'published' or old.state='published' then return new; end if;
    dispatch:=new.id;
  end if;
  select r.binding->'route' into route from private.neural_supervisor_releases r where r.dispatch_id=dispatch;
  family:=route->>'family';
  if family not in ('speech-caption-srt','speech-caption-vtt','video-understanding') then return new; end if;
  select receipt_body::jsonb into proof from private.neural_delegated_speech_holds
    where dispatch_id=dispatch and released_at is not null;
  if proof is null then raise exception 'Independent speech release required' using errcode='42501'; end if;
  if tg_table_name='neural_media_chunk_attempts' and family='video-understanding' then
    document:=split_part(convert_from(new.artifact,'UTF8'),chr(10),3)::jsonb;
    if document#>>'{audio,state}' in ('empty','short') then
      if proof->>'outcome' is distinct from 'not_started' then
        raise exception 'Speech no-start evidence required' using errcode='42501'; end if;
    elsif proof->>'outcome' is distinct from 'completed' or
        proof->>'input_sha256' is distinct from document#>>'{audio,pcm_sha256}' then
      raise exception 'Derived speech input receipt changed' using errcode='42501'; end if;
  elsif proof->>'outcome' is distinct from 'completed' then
    raise exception 'Completed speech evidence required' using errcode='42501'; end if;
  return new;
end
$body$;
revoke all on function private.neural_delegated_publication_guard() from public,anon,authenticated,service_role;
create trigger neural_invocation_delegated_guard before update of state on private.neural_invocation_attempts
  for each row execute function private.neural_delegated_publication_guard();
create trigger neural_checkpoint_delegated_guard before update of state on private.neural_media_chunk_attempts
  for each row execute function private.neural_delegated_publication_guard();
-- Ordinary speech jobs share the same CPU recognizer. Serialize new generic
-- speech claims with delegated admission; never interfere with other kinds.
alter function public.claim_durable_job(uuid,integer,text[]) set schema private;
revoke all on function private.claim_durable_job(uuid,integer,text[]) from public,anon,authenticated,service_role;
create function public.claim_durable_job(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language plpgsql security definer set search_path='' as $body$
begin
  if 'local_speech'=any(p_kinds) then
    if not pg_try_advisory_xact_lock(hashtextextended('cpu',3901)) or exists(
      select 1 from private.neural_delegated_speech_holds where released_at is null) then
      p_kinds:=array_remove(p_kinds,'local_speech');
      if cardinality(p_kinds)=0 then return null; end if;
    end if;
  end if;
  return private.claim_durable_job(p_worker,p_lease_seconds,p_kinds);
end
$body$;
revoke all on function public.claim_durable_job(uuid,integer,text[]) from public,anon,authenticated,service_role;
grant execute on function public.claim_durable_job(uuid,integer,text[]) to service_role;
commit;

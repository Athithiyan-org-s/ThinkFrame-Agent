-- Unit 106. Classify supervisor-observed interruptions independently of
-- durable broker intent and keep accepting the original signed format.
begin;
create function private.neural_receipt_interruption_valid(body jsonb) returns boolean
language sql immutable set search_path='' as $body$
  select case
    when body->>'outcome'='completed' then body->>'interruption_reason' is null
    when body->>'outcome'='not_started' then
      (body->>'schema'='thinkframe.delegated-speech-release.v1' and not body ? 'interruption_reason')
      or coalesce(body->>'interruption_reason' in ('sealed_before_start','deadline_before_start'),false)
    when body->>'outcome'='stopped_without_output' then not body ? 'interruption_reason'
      or coalesce(body->>'interruption_reason' in (
        'process_error','peer_disconnected','launch_timeout','execution_deadline','supervisor_shutdown'),false)
    else false
  end
$body$;
revoke all on function private.neural_receipt_interruption_valid(jsonb)
  from public,anon,authenticated,service_role;

create or replace function public.record_neural_supervisor_release(p_body text,p_signature text)
returns text language plpgsql security definer set search_path='' as $body$
declare r private.neural_supervisor_releases%rowtype; h private.neural_compute_holds%rowtype;
  body jsonb; key_bytes bytea; issued timestamptz; rid uuid; generation uuid;
begin
  if auth.role() is distinct from 'service_role' or p_body is null
    or octet_length(p_body)>12000 or p_signature is null or p_signature!~'^[a-f0-9]{64}$' then
    raise exception 'Invalid neural process receipt' using errcode='42501'; end if;
  body:=p_body::jsonb;
  if jsonb_typeof(body) is distinct from 'object' or
     body->>'schema' is distinct from 'thinkframe.neural-process-release.v1' then
    raise exception 'Invalid neural process receipt' using errcode='42501'; end if;
  select * into r from private.neural_supervisor_releases
    where dispatch_id=(body#>>'{binding,dispatch_id}')::uuid for update;
  if not found or body->'binding' is distinct from r.binding then
    raise exception 'Neural receipt binding changed' using errcode='42501'; end if;
  if r.receipt_id is not null then
    if r.receipt_body=p_body and r.signature=p_signature then return 'ALREADY_RECORDED'; end if;
    raise exception 'Conflicting neural receipt' using errcode='23505';
  end if;
  key_bytes:=private.neural_supervisor_key();
  if r.binding->>'key_id' is distinct from encode(sha256(key_bytes),'hex')
    or sha256(decode(p_signature,'hex')) is distinct from
      sha256(extensions.hmac(convert_to('thinkframe-neural-process-release-v1'||chr(10)||p_body,'UTF8'),key_bytes,'sha256')) then
    raise exception 'Neural receipt authentication failed' using errcode='42501'; end if;
  rid:=(body->>'receipt_id')::uuid;
  generation:=(body->>'supervisor_generation')::uuid;
  issued:=to_timestamp((body->>'issued_at_ms')::bigint/1000.0);
  if rid is null or generation is null or issued is null
    or issued < (r.binding->>'opened_at')::timestamptz - interval '1 millisecond'
    or issued>clock_timestamp()+interval '5 seconds'
    or (body->>'outcome'<>'not_started' and body->'process_group_reaped' is distinct from 'true'::jsonb)
    or (body->>'outcome'='not_started' and (body->'process_group_reaped' is distinct from 'false'::jsonb
      or body->>'interruption_reason' is distinct from 'deadline_before_start'))
    or body->>'outcome' is null or body->>'outcome' not in ('completed','stopped_without_output','not_started')
    or not private.neural_receipt_interruption_valid(body)
    or (body->>'outcome'='completed' and coalesce(body->>'output_sha256','')!~'^[a-f0-9]{64}$')
    or (body->>'outcome'<>'completed' and body->>'output_sha256' is not null) then
    raise exception 'Invalid neural release evidence' using errcode='42501'; end if;
  select * into h from private.neural_compute_holds where dispatch_id=r.dispatch_id for update;
  if not found or h.released_at is not null then
    raise exception 'Neural hold changed' using errcode='23505'; end if;
  update private.neural_supervisor_releases set receipt_id=rid,receipt_body=p_body,
    signature=p_signature,received_at=clock_timestamp() where dispatch_id=r.dispatch_id;
  -- This receipt covers only the primary process group. Delegated speech may
  -- still occupy the allocation and requires its own independent proof.
  if r.binding#>>'{route,family}' not in ('video-understanding','speech-caption-srt','speech-caption-vtt') then
    update private.neural_compute_holds set released_at=greatest(issued,opened_at)
      where dispatch_id=r.dispatch_id and released_at is null;
    if not found then raise exception 'Neural hold settlement conflict' using errcode='23505'; end if;
  end if;
  return 'RECORDED';
end
$body$;

create or replace function public.record_neural_speech_release(p_body text,p_signature text)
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
  -- A reaped delegated process settles independently. A no-start seal
  -- additionally requires primary release to exclude a live parent request.
  perform 1 from private.neural_supervisor_releases r
    where r.dispatch_id=(body#>>'{binding,dispatch_id}')::uuid
      and r.binding=body->'binding'
      and (body->>'outcome'<>'not_started' or r.receipt_id is not null) for update;
  if not found then raise exception 'Delegated supervisor binding or required primary release unavailable' using errcode='42501'; end if;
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
  if rid is null or not private.neural_receipt_interruption_valid(body) or generation is null or issued is null or issued<d.opened_at-interval '1 millisecond'
    or issued>clock_timestamp()+interval '5 seconds' or outcome is null
    or outcome not in ('completed','stopped_without_output','not_started')
    or (outcome='not_started' and (input_sha is not null or body->>'output_sha256' is not null
      or body->'process_group_reaped' is distinct from 'false'::jsonb))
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

commit;

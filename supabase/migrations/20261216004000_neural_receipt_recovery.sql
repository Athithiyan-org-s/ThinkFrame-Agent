-- Unit 105. Bounded receipt recovery independent of the originating worker.
begin;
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

create function public.pending_neural_receipt_import(p_after uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $body$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  return coalesce((select jsonb_agg(item order by dispatch_id) from (
    select r.dispatch_id,jsonb_build_object('dispatch_id',r.dispatch_id,
      'primary',r.receipt_id is null and h.released_at is null,
      'speech',s.invocation_id is not null and s.receipt_id is null and s.released_at is null,
      'seal_binding',case when r.receipt_id is not null and s.receipt_id is null
        and s.released_at is null and s.binding=r.binding then r.binding end) item
    from private.neural_supervisor_releases r
    join private.neural_compute_holds h on h.dispatch_id=r.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=r.dispatch_id
    where (p_after is null or r.dispatch_id>p_after)
      and (r.receipt_id is null and h.released_at is null
        or s.invocation_id is not null and s.receipt_id is null and s.released_at is null)
    order by r.dispatch_id limit 12
  ) pending),'[]'::jsonb);
end
$body$;
revoke all on function public.pending_neural_receipt_import(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pending_neural_receipt_import(uuid) to service_role;
commit;

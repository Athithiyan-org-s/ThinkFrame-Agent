-- Unit 113. The network-disconnected supervisors accept only DB-signed
-- execution boundaries. Mark only new holds as covered by this invariant.
begin;
alter table private.neural_compute_holds add column signed_admission_required boolean not null default false;
alter table private.neural_compute_holds alter column signed_admission_required set default true;

create or replace function public.prepare_neural_bound_release(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid,
  p_request_sha text,p_input_sha text,p_checkpoint boolean,p_caption_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare b jsonb; ctx jsonb; graph jsonb; root uuid; source_proof jsonb; signed_binding jsonb; unsigned_body bytea;
begin
  if auth.role() is distinct from 'service_role' or p_checkpoint is null then
    raise exception 'Service role required' using errcode='42501';
  end if;
  select root_id into root from private.route_legs where id=p_id and graph_node is not null;
  if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return null; end if;
  graph:=ctx->'graph_media_authorization';
  if (ctx#>>'{source,token}' is null)<>(p_input_sha is null)
    or (ctx#>>'{caption_source,token}' is null)<>(p_caption_sha is null)
    or (p_input_sha is not null and p_input_sha!~'^[a-f0-9]{64}$')
    or (p_caption_sha is not null and p_caption_sha!~'^[a-f0-9]{64}$')
    or (graph is not null and (not p_checkpoint and graph->>'source_sha256' is distinct from p_input_sha
      or graph->>'caption_sha256' is distinct from p_caption_sha)) then
    raise exception 'Exact authorized source digest required' using errcode='42501';
  end if;
  if p_checkpoint then
    b:=public.prepare_neural_checkpoint_release(p_id,p_worker,p_fence,p_dispatch,p_request_sha);
  else
    b:=public.prepare_neural_supervisor_release(p_id,p_worker,p_fence,p_dispatch);
  end if;
  if b is null or b->>'request_sha256' is distinct from p_request_sha then return null; end if;
  source_proof:=jsonb_build_object(
    'token',ctx#>>'{source,token}','object',ctx#>>'{source,object}','version',ctx#>>'{source,version}',
    'source_sha256',case when p_checkpoint then graph->>'source_sha256' else p_input_sha end,
    'input_sha256',p_input_sha,'caption_token',ctx#>>'{caption_source,token}',
    'caption_object',ctx#>>'{caption_source,object}','caption_version',ctx#>>'{caption_source,version}',
    'caption_sha256',p_caption_sha,'grant_digest',graph->>'grant_digest');
  b:=jsonb_set(b,'{allocation,source_proof}',source_proof,true);
  update private.neural_supervisor_releases set binding=b where dispatch_id=p_dispatch and receipt_id is null;
  if not found then raise exception 'Neural source binding changed' using errcode='23505'; end if;
  b:=private.bind_neural_speech(b,p_input_sha);
  unsigned_body:=convert_to(private.graph_media_canonical_json(b),'UTF8');
  signed_binding:=b||jsonb_build_object('admission_tag',encode(extensions.hmac(
    convert_to('thinkframe-neural-admission-v1'||chr(10),'UTF8')||unsigned_body,
    private.neural_supervisor_key(),'sha256'),'hex'));
  if b#>'{allocation,speech}' is not null then
    signed_binding:=signed_binding||jsonb_build_object('speech_admission_tag',encode(extensions.hmac(
      convert_to('thinkframe-speech-admission-v1'||chr(10),'UTF8')||unsigned_body,
      private.neural_speech_key(),'sha256'),'hex'));
    update private.neural_delegated_speech_holds set binding=signed_binding
      where dispatch_id=p_dispatch and binding=b and receipt_id is null;
    if not found then raise exception 'Delegated admission changed' using errcode='23505'; end if;
  end if;
  update private.neural_supervisor_releases set binding=signed_binding
    where dispatch_id=p_dispatch and binding=b and receipt_id is null;
  if not found then raise exception 'Signed neural admission changed' using errcode='23505'; end if;
  return signed_binding;
end
$body$;

create table private.neural_pretransfer_prevention (
  dispatch_id uuid primary key references private.neural_compute_holds(dispatch_id),
  job_id uuid not null,
  fence bigint not null,
  recorded_at timestamptz not null default clock_timestamp()
);
alter table private.neural_pretransfer_prevention enable row level security;
alter table private.neural_pretransfer_prevention force row level security;
revoke all on private.neural_pretransfer_prevention from public,anon,authenticated,service_role;

create function public.reconcile_neural_before_transfer(p_limit integer)
returns integer language plpgsql security definer set search_path='' as $body$
declare candidate record; released integer:=0; updated integer;
begin
  if auth.role() is distinct from 'service_role' or p_limit is null or p_limit not between 1 and 20 then
    raise exception 'Exact bounded neural pre-transfer recovery required' using errcode='42501';
  end if;
  for candidate in
    select h.dispatch_id,h.job_id,h.fence
      from private.neural_compute_holds h join private.durable_jobs j on j.id=h.job_id
      where h.signed_admission_required and h.released_at is null and j.kind='neural_media'
        and j.state in ('failed','cancelled','reconciliation_required')
        and (j.lease_until is null or j.lease_until<=clock_timestamp())
        and not exists(select 1 from private.neural_supervisor_releases r where r.dispatch_id=h.dispatch_id)
        and not exists(select 1 from private.neural_delegated_speech_holds r where r.dispatch_id=h.dispatch_id)
      order by h.opened_at,h.dispatch_id limit p_limit for update of j skip locked
  loop
    update private.neural_compute_holds h set released_at=clock_timestamp()
      where h.dispatch_id=candidate.dispatch_id and h.job_id=candidate.job_id and h.fence=candidate.fence
        and h.released_at is null and h.signed_admission_required
        and not exists(select 1 from private.neural_supervisor_releases r where r.dispatch_id=h.dispatch_id)
        and not exists(select 1 from private.neural_delegated_speech_holds r where r.dispatch_id=h.dispatch_id);
    get diagnostics updated = row_count;
    if updated=1 then
      insert into private.neural_pretransfer_prevention(dispatch_id,job_id,fence)
        values(candidate.dispatch_id,candidate.job_id,candidate.fence);
      update private.neural_invocation_attempts set state='reconciled',reconciled_at=clock_timestamp(),
        reconciliation_code='SIGNED_ADMISSION_NEVER_ISSUED'
        where dispatch_id=candidate.dispatch_id and state in ('dispatched','uncertain');
      update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
        where id=candidate.dispatch_id and state='started';
      released:=released+1;
    end if;
  end loop;
  return released;
end
$body$;
revoke all on function public.reconcile_neural_before_transfer(integer) from public,anon,authenticated,service_role;
grant execute on function public.reconcile_neural_before_transfer(integer) to service_role;
commit;

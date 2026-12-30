-- Unit 093: authenticated checkpoint dispatch and independent primary release.
begin;
create function public.prepare_neural_checkpoint_release(p_id uuid,p_worker uuid,p_fence bigint,
  p_dispatch uuid,p_request_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; a private.neural_media_chunk_attempts%rowtype;
  h private.neural_compute_holds%rowtype; c private.compute_allocations%rowtype;
  l private.route_legs%rowtype; ctx jsonb; g jsonb; contract jsonb; part jsonb; b jsonb; expiry timestamptz;
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_request_sha,'')!~'^[a-f0-9]{64}$' then
    raise exception 'Service-bound checkpoint required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.kind<>'neural_media'
    or (j.worker_id,j.fence) is distinct from (p_worker,p_fence)
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null then return null; end if;
  select * into a from private.neural_media_chunk_attempts where id=p_dispatch for update;
  if not found or (a.job_id,a.worker_id,a.fence) is distinct from (p_id,p_worker,p_fence)
    or a.state<>'started' then return null; end if;
  select * into h from private.neural_compute_holds where dispatch_id=p_dispatch for update;
  if not found or h.released_at is not null or h.kind<>'checkpoint'
    or (h.job_id,h.worker_id,h.fence) is distinct from (p_id,p_worker,p_fence) then return null; end if;
  select * into c from private.compute_allocations where job_id=p_id and fence=p_fence;
  if not found or c.device is distinct from h.device then return null; end if;
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  g:=ctx->'graph_media_authorization';
  contract:=g->'execution_contract';
  part:=contract#>'{manifest,chunks}'->(a.ordinal-1);
  if ctx is null or g is null or part is null or part->>'input_sha256' is distinct from a.input_sha256
    or contract->>'schema' not in ('thinkframe.neural-longform-execution.v1',
      'thinkframe.neural-video-intervals.v1','thinkframe.neural-pcm-streaming.v2')
    or ctx#>>'{route,device}' is distinct from c.device
    or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return null; end if;
  select * into l from private.route_legs where id=p_id and graph_node is not null;
  if not found then return null; end if;
  expiry:=least(j.deadline,(g->>'expires_at')::timestamptz);
  if expiry<=clock_timestamp() then return null; end if;
  b:=jsonb_build_object('schema','thinkframe.neural-supervisor-binding.v1',
    'dispatch_id',p_dispatch,'job_id',p_id,'workspace_id',j.workspace_id,
    'attempt',j.attempt,'fence',p_fence,'worker_id',p_worker,
    'root_id',l.root_id,'node',l.graph_node,'graph_revision',l.revision,
    'graph_digest',g->>'graph_digest','route',ctx->'route',
    'allocation',jsonb_build_object('identity',c.identity,'device',c.device,'opened_at',c.opened_at,
      'checkpoint',jsonb_build_object('ordinal',a.ordinal,'attempt',a.attempt,
        'input_sha256',a.input_sha256,'contract_schema',contract->>'schema',
        'grant_digest',g->>'grant_digest')),
    'request_sha256',p_request_sha,'deadline',expiry,
    'key_id',encode(sha256(private.neural_supervisor_key()),'hex'),'opened_at',h.opened_at);
  insert into private.neural_supervisor_releases(dispatch_id,binding) values(p_dispatch,b)
    on conflict(dispatch_id) do nothing;
  if not found then return null; end if;
  return b;
end
$body$;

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
    or body->'process_group_reaped' is distinct from 'true'::jsonb
    or body->>'outcome' is null or body->>'outcome' not in ('completed','stopped_without_output')
    or (body->>'outcome'='completed' and coalesce(body->>'output_sha256','')!~'^[a-f0-9]{64}$')
    or (body->>'outcome'='stopped_without_output' and body->>'output_sha256' is not null) then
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

-- All three checkpoint publishers use the same immutable attempt row.
-- The final transition cannot accept a worker-supplied process boolean.
create function private.neural_checkpoint_receipt_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if new.state='published' and old.state<>'published' and not exists(
    select 1 from private.neural_supervisor_releases r
    where r.dispatch_id=new.id and r.receipt_id is not null
      and r.binding#>>'{allocation,checkpoint,input_sha256}'=new.input_sha256
      and r.binding#>>'{allocation,checkpoint,ordinal}'=new.ordinal::text
      and r.binding#>>'{allocation,checkpoint,attempt}'=new.attempt::text
      and r.receipt_body::jsonb->>'outcome'='completed'
      and r.receipt_body::jsonb->>'output_sha256'=new.sha256
  ) then raise exception 'Authenticated checkpoint process receipt required' using errcode='42501'; end if;
  return new;
end
$body$;
revoke all on function private.neural_checkpoint_receipt_guard() from public,anon,authenticated,service_role;
create trigger neural_checkpoint_receipt_guard before update of state on private.neural_media_chunk_attempts
  for each row execute function private.neural_checkpoint_receipt_guard();
-- Do not release a possibly delegated resource solely on publication.
drop trigger neural_checkpoint_compute_release on private.neural_media_chunk_attempts;
revoke all on function public.prepare_neural_checkpoint_release(uuid,uuid,bigint,uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.prepare_neural_checkpoint_release(uuid,uuid,bigint,uuid,text) to service_role;
commit;

-- Unit 091: never return a consumed long-form dispatch as a fresh admission.
begin;
create or replace function public.begin_neural_longform_chunk(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype; next_attempt integer;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact chunk source digest required' using errcode='42501'; end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if prior.state='published' then return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  -- A prior unresolved invocation is not permission to send again, even
  -- when the caller still owns the same worker fence. A replacement requires
  -- independent release evidence; an expired lease does not establish it.
  if prior.id is not null and prior.process_released_at is null then
    return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace long-form chunk entitlement unavailable' using errcode='42501'; end if;
  next_attempt:=coalesce(prior.attempt,0)+1;
  if next_attempt>2 then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if prior.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=prior.id and state='started';
  end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+230,
    cpu_seconds_admitted=cpu_seconds_admitted+440 where id=p_id
    and wall_seconds_admitted+230<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+440<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Long-form aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256)
    values(p_id,p_ordinal,next_attempt,p_fence,p_worker,p_input_sha256) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;
commit;

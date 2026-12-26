-- Bind the final assembled artifact to the terminal worker even after lease
-- fields are cleared. The original single-shot and chunk publishers own settlement.
alter table private.neural_media add column publication_digest text
 check(publication_digest is null or publication_digest ~ '^[0-9a-f]{64}$');

create function public.neural_publication_receipt(
 p_id uuid,p_worker uuid,p_fence bigint,p_attempt integer,p_dispatch uuid,p_process_reaped boolean,
 p_route jsonb,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb,
 p_workspace uuid,p_actor uuid,p_bytes text default null
) returns text language plpgsql security definer set search_path='' as $$
declare proof text; status text;
begin
 if auth.role() is distinct from 'service_role' or p_worker is null or p_sha is null
    or p_sha !~ '^[a-f0-9]{64}$' or not exists(
      select 1 from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=p_actor
       and kind='neural_media' and attempt=p_attempt and fence=p_fence) then
   raise exception 'Media attempt changed' using errcode='42501';
 end if;
 proof:=private.graph_model_payload_digest(jsonb_build_array(p_id,p_worker,p_fence,p_attempt,p_dispatch,
   p_process_reaped,p_route,p_sha,p_input,p_caption_input,p_execution_contract,p_workspace,p_actor));
 if p_bytes is null then
   if exists(select 1 from private.neural_media m join private.durable_jobs j on j.id=m.id
      where m.id=p_id and m.publication_digest=proof and m.route=p_route
       and j.state='succeeded' and j.result->>'sha256'=p_sha and m.expires_at>clock_timestamp()
       and encode(sha256(m.artifact),'hex')=p_sha
       and (p_dispatch is null or exists(select 1 from private.neural_invocation_attempts a
         where a.job_id=p_id and a.attempt=p_attempt and a.fence=p_fence and a.worker_id=p_worker
          and a.dispatch_id=p_dispatch and a.state='settled' and a.process_reaped_at is not null
          and a.receipt_sha256=p_sha))) then return 'SUCCEEDED'; end if;
   return 'UNKNOWN';
 end if;
 if p_dispatch is not null then
   status:=public.publish_neural_attempt(p_id,p_worker,p_fence,p_attempt,p_dispatch,p_process_reaped,
     p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
 elsif p_process_reaped is null and exists(select 1 from private.neural_media_longform
     where id=p_id and contract=p_execution_contract) then
   status:=public.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
 else
   raise exception 'Missing invocation evidence' using errcode='42501';
 end if;
 if status='SUCCEEDED' then
   update private.neural_media set publication_digest=proof where id=p_id and publication_digest is null
     and route=p_route and encode(sha256(artifact),'hex')=p_sha;
   if not found then raise exception 'Media publication changed' using errcode='40001'; end if;
 end if;
 return status;
end $$;
revoke all on function public.neural_publication_receipt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
 from public,anon,authenticated,service_role;
grant execute on function public.neural_publication_receipt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
 to service_role;

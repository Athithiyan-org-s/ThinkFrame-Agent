-- Preserve the sibling and hourly limits. Disambiguate the PL/pgSQL run
-- record from the retained row alias at ordinary and reviewed admission.
begin;
create or replace function private.submit_gemini_chat_impl(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype;
  c private.ai_gemini_owner_connections%rowtype; a public.ai_free_accounts%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_id is null or p_prompt is null or octet_length(p_prompt) not between 1 and 4000 or length(btrim(p_prompt))=0
    or p_max_output is null or p_max_output not between 1 and 512 then raise exception 'Invalid Gemini request' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id;
  if found then
    select * into r from private.gemini_chat_runs where id=p_id and expires_at>clock_timestamp();
    if not found or (j.workspace_id,j.actor_id,j.kind,r.prompt,r.max_output) is distinct from
      (p_workspace,actor,'gemini_chat',p_prompt,p_max_output) then raise exception 'Run conflict' using errcode='23505'; end if;
    return private.gemini_chat_projection(j,r);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,10));
  if (select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and created_at>clock_timestamp()-interval '1 hour')>=10
    or (exists(select 1 from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running')) and
      not private.gemini_sibling_enqueue_allowed(p_id,p_workspace,actor,p_prompt,p_max_output))
    or (select count(*) from private.gemini_chat_runs retained join private.durable_jobs q on q.id=retained.id
      where q.workspace_id=p_workspace and q.actor_id=actor)>=100 then raise exception 'Gemini queue capacity reached' using errcode='22023'; end if;
  select * into c from private.ai_gemini_owner_connections where user_id=actor and workspace_id=p_workspace;
  if not found or c.credential_id is null then raise exception 'Gemini not connected' using errcode='42501'; end if;
  select * into a from public.ai_free_accounts where id=c.account_id and provider_id='gemini' for share;
  if not found or not a.enabled or a.credential_id is distinct from c.credential_id
    or private.ai_gemini_billing_expiry(a.id,c.credential_id,clock_timestamp()) is null then
    raise exception 'Free Gemini account not verified' using errcode='42501';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'gemini_chat',p_id,clock_timestamp()+interval '5 minutes',1);
  insert into private.gemini_chat_runs(id,account_id,credential_id,model_id,prompt,max_output)
    values(p_id,c.account_id,c.credential_id,c.model_id,p_prompt,p_max_output) returning * into r;
  select * into strict j from private.durable_jobs where id=p_id;
  return private.gemini_chat_projection(j,r);
end $$;


commit;

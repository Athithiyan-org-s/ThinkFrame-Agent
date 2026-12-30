begin;
create or replace function private.gemini_chat_projection(j private.durable_jobs,r private.gemini_chat_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',(j).id,'workspace_id',(j).workspace_id,'actor_id',(j).actor_id,
    'kind','gemini_chat','state',(j).state,'prompt',(r).prompt,'model_id',(r).model_id,
    'max_output',(r).max_output,'created_at',(j).created_at,'expires_at',(r).expires_at,
    'error_code',(j).error_code,'answer_state',
      case when (r).held_answer is null then 'not_available'
        when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null then 'available'
        else 'accounting_pending' end,
    'answer',case when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null
      then (r).held_answer else null end,
    'queue_to_answer_ms',case when q.execution_state='settled' and q.cost_status='zero_verified'
        and receipt.id is not null and (r).held_at >= (j).created_at
      then floor(extract(epoch from ((r).held_at - (j).created_at))*1000)::bigint end,
    'usage',case when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null
      then jsonb_build_object('input_tokens',q.input_tokens,'output_tokens',q.output_tokens,'total_tokens',q.total_tokens,'cost_status','zero_verified')
      else null end)
  from (select 1) as singleton
  left join public.ai_free_quota_reservations q on q.request_id=(j).id and q.workspace_id=(j).workspace_id
    and q.user_id=(j).actor_id and q.account_id=(r).account_id and q.credential_id=(r).credential_id and q.model_id=(r).model_id
  left join private.gemini_zero_cost_receipts receipt on receipt.request_id=q.request_id
    and receipt.id=q.reconciliation_id and receipt.account_id=q.account_id and receipt.credential_id=q.credential_id
    and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)=(q.input_tokens,q.output_tokens,q.total_tokens)
$$;
revoke all on function private.gemini_chat_projection(private.durable_jobs,private.gemini_chat_runs)
  from public,anon,authenticated,service_role;

-- Keep all prerequisites live through enqueue and bind the new job to the
-- exact same credential, account and model. A switch aborts the transaction.
create function private.submit_gemini_child_impl(p_root uuid,p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_sources uuid[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare source_id uuid; base private.gemini_chat_runs%rowtype; result jsonb;
begin
  if p_root is null or p_sources is null or cardinality(p_sources)>2
     or p_id=any(array_append(p_sources,p_root)) then
    raise exception 'Invalid dependencies' using errcode='22023';
  end if;
  if auth.uid() is null or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  foreach source_id in array array_prepend(p_root,p_sources) loop
    perform 1 from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
      where r.id=source_id and j.actor_id=auth.uid() and j.workspace_id=p_workspace
        and j.state='succeeded' and r.expires_at>clock_timestamp() for share of r,j;
    if not found or private.read_gemini_chat_impl(source_id,p_workspace)->>'answer_state'
        is distinct from 'available' then
      raise exception 'Dependency unavailable' using errcode='42501';
    end if;
    if source_id=p_root then
      select * into strict base from private.gemini_chat_runs where id=p_root;
    end if;
    if not exists(select from private.gemini_chat_runs r where r.id=source_id and
      (r.account_id,r.credential_id,r.model_id)=(base.account_id,base.credential_id,base.model_id)) then
      raise exception 'Scope changed' using errcode='42501';
    end if;
  end loop;
  result:=private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output);
  if not exists(select from private.gemini_chat_runs r where r.id=p_id and
    (r.account_id,r.credential_id,r.model_id)=(base.account_id,base.credential_id,base.model_id)) then
    raise exception 'Connection changed' using errcode='42501';
  end if;
  return result;
end $$;
create function public.submit_gemini_child(p_root uuid,p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_sources uuid[])
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_gemini_child_impl(p_root,p_id,p_workspace,p_prompt,p_max_output,p_sources)
$$;
revoke all on function private.submit_gemini_child_impl(uuid,uuid,uuid,text,integer,uuid[]),
  public.submit_gemini_child(uuid,uuid,uuid,text,integer,uuid[]) from public,anon,authenticated,service_role;
grant execute on function private.submit_gemini_child_impl(uuid,uuid,uuid,text,integer,uuid[]),
  public.submit_gemini_child(uuid,uuid,uuid,text,integer,uuid[]) to authenticated;
commit;

begin;
alter table private.gemini_chat_runs
  add column first_delta_ms bigint,
  add column stream_ms bigint,
  add constraint gemini_valid_stream_timing check(
    (first_delta_ms is null and stream_ms is null) or
    (first_delta_ms is not null and stream_ms is not null and first_delta_ms between 0 and stream_ms
      and stream_ms<=120000 and held_answer is not null));

-- Reuse the same claim, effect, scope, quota and terminal commit boundary.
create function private.hold_timed_gemini_impl(p_id uuid,p_worker uuid,p_fence bigint,p_answer text,
  p_finish text,p_input bigint,p_output bigint,p_total bigint,p_first bigint,p_stream bigint)
returns text language plpgsql security definer set search_path='' as $$
declare result text;
begin
  if p_first is null or p_stream is null or p_first not between 0 and p_stream or p_stream>120000 then
    raise exception 'Invalid duration' using errcode='22023';
  end if;
  result:=private.hold_gemini_chat_answer_impl(p_id,p_worker,p_fence,p_answer,p_finish,p_input,p_output,p_total);
  update private.gemini_chat_runs set first_delta_ms=p_first,stream_ms=p_stream where id=p_id;
  return result;
end $$;
create function public.hold_timed_gemini(p_id uuid,p_worker uuid,p_fence bigint,p_answer text,
  p_finish text,p_input bigint,p_output bigint,p_total bigint,p_first bigint,p_stream bigint)
returns text language sql security invoker set search_path='' as $$
  select private.hold_timed_gemini_impl(p_id,p_worker,p_fence,p_answer,p_finish,p_input,p_output,p_total,p_first,p_stream)
$$;
revoke all on function private.hold_timed_gemini_impl(uuid,uuid,bigint,text,text,bigint,bigint,bigint,bigint,bigint),
  public.hold_timed_gemini(uuid,uuid,bigint,text,text,bigint,bigint,bigint,bigint,bigint)
  from public,anon,authenticated,service_role;
grant execute on function private.hold_timed_gemini_impl(uuid,uuid,bigint,text,text,bigint,bigint,bigint,bigint,bigint),
  public.hold_timed_gemini(uuid,uuid,bigint,text,text,bigint,bigint,bigint,bigint,bigint)
  to service_role;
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
    'timing',case when q.execution_state='settled' and q.cost_status='zero_verified'
       and receipt.id is not null and (r).held_answer is not null and (r).stream_ms is not null
       then jsonb_build_object('first_delta_ms',(r).first_delta_ms,'stream_ms',(r).stream_ms,
         'finish_reason',(r).finish_reason) end,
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
commit;

begin;
-- Return an opaque receipt reference only on the existing released projection.
-- No customer project number, account, credential or evidence bytes.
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
    'receipt',case when q.execution_state='settled' and q.cost_status='zero_verified'
       and receipt.id is not null and (r).held_answer is not null and (j).state='succeeded'
       then jsonb_build_object('id',receipt.id,'request_id',receipt.request_id,
         'verified_at',receipt.verified_at,'recorded_at',receipt.recorded_at,
         'release_delay_ms',greatest(0,floor(extract(epoch from (receipt.recorded_at-(r).held_at))*1000)::bigint)) end,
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

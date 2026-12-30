-- Current grants and historical grants share a ledger. Only the former can
-- populate the current revision's exact authorization receipt.
create or replace function private.review_route_graph_before_adaptive_revisions(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; node jsonb; nodes jsonb:='[]'::jsonb; grant_row jsonb; reason text;
  current_grant boolean; same_revision boolean;
begin
  report:=private.review_route_graph_before_models(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' is distinct from 'bound' then return report; end if;
  for node in select value from jsonb_array_elements(report->'nodes') loop
    if node->>'action' in ('local','gemini') then
      grant_row:=private.graph_model_grant(p_root,node->>'id');
      same_revision:=grant_row is not null
        and (grant_row->>'graph_digest' is not distinct from report->>'graph_digest');
      current_grant:=same_revision and private.graph_authorization_current(p_root,node->>'id',
        grant_row->>'grant_digest',grant_row->>'definition_digest',p_workspace,auth.uid());
      reason:=null;
      if node->>'ready'='true' and node->>'job_id' is null then
        reason:=case
          when current_grant then private.graph_model_admission_blocker(p_root,node,grant_row)
          when same_revision and grant_row->>'revoked_at' is not null then 'MODEL_AUTHORIZATION_REVOKED'
          when same_revision and (grant_row->>'expires_at')::timestamptz<=now() then 'MODEL_AUTHORIZATION_EXPIRED'
          when grant_row is not null and not same_revision then 'MODEL_GRAPH_REVISION_CHANGED'
          else null end;
      end if;
      node:=node||jsonb_build_object('auto_authorized',current_grant,
        'auto_authorization_state',case when current_grant then 'authorized'
          when same_revision and grant_row->>'revoked_at' is not null then 'revoked' else 'none' end,
        'model_authorization',case when same_revision then jsonb_build_object(
          'request_id',grant_row->'request_id','review_digest',grant_row->'review_digest',
          'grant_digest',grant_row->'grant_digest','expires_at',grant_row->'expires_at') end,
        'resource_wait_reason',case when reason like '%CAPACITY'
          or reason in ('LOCAL_MODEL_CONTRACT_UNAVAILABLE','GEMINI_WORKER_UNAVAILABLE') then reason else null end);
      if reason is not null and reason not like '%CAPACITY'
        and reason not in ('LOCAL_MODEL_CONTRACT_UNAVAILABLE','GEMINI_WORKER_UNAVAILABLE') then
        node:=node||jsonb_build_object('authorization_required',true,'blocked_reason',reason);
      end if;
    end if;
    nodes:=nodes||jsonb_build_array(node);
  end loop;
  return report||jsonb_build_object('nodes',nodes);
end
$body$;
revoke all on function private.review_route_graph_before_adaptive_revisions(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

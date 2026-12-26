-- Repair 20261214029000 after 20261214023000. Preserve existing anchors and function privileges.
-- Caller ceilings are immutable and restrictive. No new quota or execution path.
begin;
create or replace function private.hosted_objective_budget_snapshot(w uuid,a uuid,root_id uuid,claim_id uuid)
returns jsonb language plpgsql volatile set search_path='' as $$
<<budget>>
declare
  root private.gemini_chat_runs%rowtype; r private.gemini_chat_runs%rowtype;
  parent private.durable_jobs%rowtype; j private.durable_jobs%rowtype;
  q public.ai_free_quota_reservations%rowtype;
  anchor private.hosted_objective_budget_anchors%rowtype;
  manifest jsonb; digest text; node text; maximum integer; support integer; slots integer;
  root_ceiling bigint; bound bigint; input_bound bigint;
  input_limit bigint; total_limit bigint; input_reserved bigint:=0; total_reserved bigint:=0;
  input_charged bigint:=0; total_charged bigint:=0; verified_input bigint:=0; verified_total bigint:=0;
  unresolved integer:=0; reservations integer:=0; ids uuid[]; i uuid;
  verified boolean; allowed boolean;
begin
  if not private.job_actor_allowed(w,a) then return null; end if;
  if claim_id is not null then
    -- Independent root accounting mutex, shared by the claim and final
    -- effect barrier. It does not replace the worker or account fence.
    perform pg_advisory_xact_lock(hashtextextended(root_id::text,937));
  end if;
  select rr.* into root from private.gemini_chat_runs rr
    join private.durable_jobs dj on dj.id=rr.id
    where rr.id=root_id and dj.workspace_id=w and dj.actor_id=a
      and dj.kind='gemini_chat' and rr.objective_root_id is null
      and rr.expires_at>clock_timestamp();
  if not found then return null; end if;
  select * into strict parent from private.durable_jobs where id=root.id;
  manifest:=private.hosted_objective_payload(root.prompt);
  node:=manifest->>'node';
  if manifest is null or manifest->>'root' is distinct from root.id::text
    or coalesce(node,'') !~ '^[a-z][a-z0-9_-]{0,23}$'
    or coalesce(manifest->>'maximum','') !~ '^[0-9]{1,3}$' then return null; end if;
  maximum:=(manifest->>'maximum')::integer;
  support:=case when node='answer' then 0 else 3*least(256,maximum) end;
  slots:=case when node='answer' then 1 else 4 end;
  if maximum not between 1 and 512
    or root.max_output <> (
      case when node = 'answer' then maximum else least(256,maximum) end
    )
    or (manifest ? 'support_budget' and manifest->'support_budget' is distinct from to_jsonb(support)) then
    return null;
  end if;
  if claim_id is not null and claim_id<>root.id and (
      root.objective_stopped_at is not null or parent.state<>'succeeded'
      or private.gemini_chat_projection(parent,root)->>'answer_state' is distinct from 'available') then
    return null;
  end if;

  root_ceiling:=private.hosted_charge_ceiling(root.id,w,a,root.model_id);
  if root_ceiling is null or root_ceiling<=root.max_output or root_ceiling>1000000 then return null; end if;
  input_limit:=(root_ceiling-root.max_output)*slots;
  -- Both requested caps only narrow the original independently reserved envelope.
  if manifest ? 'aggregate_input_limit' then
    if jsonb_typeof(manifest->'aggregate_input_limit') is distinct from 'number'
      or coalesce(manifest->>'aggregate_input_limit','') !~ '^[0-9]{1,7}$'
      or (manifest->>'aggregate_input_limit')::bigint not between 1 and 3999996 then return null; end if;
    input_limit:=least(input_limit,(manifest->>'aggregate_input_limit')::bigint);
  end if;
  if manifest ? 'aggregate_total_limit' then
    if jsonb_typeof(manifest->'aggregate_total_limit') is distinct from 'number'
      or coalesce(manifest->>'aggregate_total_limit','') !~ '^[0-9]{1,7}$'
      or (manifest->>'aggregate_total_limit')::bigint not between 2 and 4001280 then return null; end if;
    input_limit:=least(input_limit,(manifest->>'aggregate_total_limit')::bigint-1);
  end if;
  total_limit:=input_limit+maximum+support;
  if manifest ? 'aggregate_total_limit' then
    total_limit:=least(total_limit,(manifest->>'aggregate_total_limit')::bigint);
  end if;
  digest:=encode(sha256(convert_to(root.prompt,'UTF8')),'hex');

  select * into anchor from private.hosted_objective_budget_anchors x where x.root_id=root.id;
  if found and (anchor.root_created_at,anchor.manifest_digest,anchor.root_token_ceiling,
      anchor.input_limit,anchor.total_limit) is distinct from
      (parent.created_at,digest,root_ceiling,input_limit,total_limit) then return null; end if;

  select array_prepend(root.id,coalesce(array_agg(d.child order by d.child),'{}'::uuid[])) into ids
    from private.objective_dispatches d where d.root=root.id;
  if cardinality(ids)>slots or cardinality(ids)<>(select count(distinct x) from unnest(ids) x)
    or (claim_id is not null and not claim_id=any(ids))
    or exists(select 1 from private.gemini_chat_runs rr
      where rr.objective_root_id=root.id and not rr.id=any(ids)) then return null; end if;

  foreach i in array ids loop
    select * into j from private.durable_jobs where id=i and workspace_id=w and actor_id=a and kind='gemini_chat';
    if not found then return null; end if;
    select * into r from private.gemini_chat_runs where id=i and expires_at>clock_timestamp()
      and (account_id,credential_id,model_id)=(root.account_id,root.credential_id,root.model_id);
    if not found then return null; end if;
    if i<>root.id and (r.objective_root_id is distinct from root.id
      or r.objective_root_created_at is distinct from parent.created_at
      or not exists(select 1 from private.objective_dispatches d where d.root=root.id and d.child=i
          and d.node=r.objective_node and d.max_output=r.max_output and d.consent_digest is not null)) then
      return null;
    end if;
    select * into q from public.ai_free_quota_reservations where request_id=i;
    if not found then
      -- A queued, not-yet-reserved child has no token claim yet. Missing
      -- evidence for any prior attempt or for the current claim blocks it.
      if i=root.id or i=claim_id or j.effect_started_at is not null
         or j.state not in ('queued','running') then return null; end if;
      continue;
    end if;
    if (q.workspace_id,q.user_id,q.account_id,q.credential_id,q.model_id) is distinct from
      (w,a,root.account_id,root.credential_id,root.model_id) then return null; end if;
    bound:=private.hosted_charge_ceiling(i,w,a,root.model_id);
    if bound is null or bound<=r.max_output or bound>1000000
       or (i=root.id and bound<>root_ceiling) then return null; end if;
    input_bound:=bound-r.max_output;
    reservations:=reservations+1;
    input_reserved:=input_reserved+input_bound; total_reserved:=total_reserved+bound;
    verified:=q.execution_state='settled' and q.cost_status='zero_verified' and exists(
      select 1 from private.gemini_zero_cost_receipts z
        where z.request_id=i and z.id=q.reconciliation_id
          and z.account_id=q.account_id and z.credential_id=q.credential_id
          and (z.input_tokens,z.output_tokens,z.total_tokens)=(q.input_tokens,q.output_tokens,q.total_tokens));
    if verified is true then
      if q.input_tokens<0 or q.input_tokens>input_bound or q.output_tokens not between 1 and r.max_output
        or q.total_tokens<q.input_tokens+q.output_tokens or q.total_tokens>bound then return null; end if;
      input_charged:=input_charged+q.input_tokens; total_charged:=total_charged+q.total_tokens;
      verified_input:=verified_input+q.input_tokens; verified_total:=verified_total+q.total_tokens;
    else
      input_charged:=input_charged+input_bound; total_charged:=total_charged+bound;
      unresolved:=unresolved+1;
    end if;
  end loop;
  allowed:=input_charged<=input_limit and total_charged<=total_limit;
  if claim_id is not null and allowed then
    insert into private.hosted_objective_budget_anchors(root_id,root_created_at,manifest_digest,
        root_token_ceiling,input_limit,total_limit)
      values(root.id,parent.created_at,digest,root_ceiling,input_limit,total_limit)
      on conflict do nothing;
    -- An existing anchor is immutable; never substitute a changed profile.
    if not exists(select 1 from private.hosted_objective_budget_anchors x where x.root_id=root.id
        and (x.root_created_at,x.manifest_digest,x.root_token_ceiling,x.input_limit,x.total_limit)=
        (parent.created_at,digest,root_ceiling,budget.input_limit,budget.total_limit)) then return null; end if;
  end if;
  return jsonb_build_object('workspace_id',w,'actor_id',a,'root_id',root.id,
    'input_limit',input_limit,'total_limit',total_limit,
    'input_reserved',input_reserved,'total_reserved',total_reserved,
    'input_charged',input_charged,'total_charged',total_charged,
    'verified_input',verified_input,'verified_total',verified_total,
    'reservations',reservations,'unsettled',unresolved,'within_limit',allowed);
end $$;

commit;

-- AAI-02/03. Keep the original job as the planning leg. Never reopen a terminal root.
begin;
create or replace function private.require_interpretation_release(r uuid) returns void
language plpgsql security definer set search_path='' as $$
declare
  i private.objective_intakes%rowtype;
  receipt private.interpretation_structures%rowtype;
  released jsonb;
  row_data jsonb;
begin
  select * into i from private.objective_intakes where id=r and admitted_proposal is not null
    and intake->'continue_after_interpretation'='true'::jsonb for share;
  if not found then return; end if;
  select * into receipt from private.interpretation_structures
    where objective_id=r and intake_version=i.version and proposal_id=i.admitted_proposal
      for share;
  if not found or i.cancelled_at is not null or i.expires_at<=clock_timestamp()
    or not exists(select from private.objective_plan_revisions p join private.route_roots t on t.root_id=p.objective_id
      where p.objective_id=r and p.proposal_id=i.admitted_proposal and p.intake_version=i.version
        and p.decision='accepted' and p.plan->>'prompt_digest'=receipt.input_digest
        and p.plan->'continue_after_interpretation'='true'::jsonb
        and t.stopped_at is null and t.expires_at>clock_timestamp()
        and t.graph_planner_digest=p.digest and private.intake_graph_current(i.workspace_id,i.actor_id,r,p.digest)) then
    raise exception 'Review a current unambiguous interpretation first' using errcode='42501';
  end if;
  if receipt.needs_clarification and not exists(
    select from private.route_roots t
      join private.objective_plan_revisions p on p.objective_id=t.root_id and p.proposal_id=i.admitted_proposal
      cross join lateral jsonb_array_elements(t.graph_revisions) accepted
    where t.root_id=r and accepted->>'reason'='owner_revision'
      and accepted->>'accepted_by'=i.actor_id::text and accepted->>'revision'='2'
      and accepted#>>'{proposing_agent,kind}'='authenticated_proposal'
      and accepted#>>'{proposing_agent,actor_id}'=i.actor_id::text
      and (accepted->>'created_at')::timestamptz>=receipt.observed_at
      and accepted->>'previous_graph_digest'=p.digest
      and accepted#>'{plan,tasks,0}'=t.graph_plan#>'{tasks,0}'
      and (accepted#>'{plan,tasks,0}')-'objective'=(p.plan#>'{route_graph,tasks,0}')-'objective'
      and starts_with(accepted#>>'{plan,tasks,0,objective}',(i.intake->>'instructions')||E'\nClarification: ')
      and btrim(substr(accepted#>>'{plan,tasks,0,objective}',length(i.intake->>'instructions')+17))<>''
  ) then
    raise exception 'Accept an exact owner clarification revision first' using errcode='42501';
  end if;
  released:=private.route_release(i.workspace_id,i.actor_id,r);
  if released->>'digest' is distinct from receipt.output_digest
    or encode(sha256(convert_to(released->>'excerpt','UTF8')),'hex') is distinct from receipt.output_digest
    or not ((released->>'excerpt') is json object with unique keys) then
    raise exception 'Interpretation no longer released' using errcode='42501';
  end if;
  for row_data in select value from jsonb_array_elements((released->>'excerpt')::jsonb->'rows') loop
    if row_data->>2 not in ('debugging','coding','mathematics','research','data_analysis','document',
      'writing','creative','reasoning','question') or (not receipt.needs_clarification and row_data->4 is distinct from 'false'::jsonb) then
      raise exception 'Clarify interpretation before continuation' using errcode='42501';
    end if;
  end loop;
end $$;
revoke all on function private.require_interpretation_release(uuid) from public,anon,authenticated,service_role;

commit;

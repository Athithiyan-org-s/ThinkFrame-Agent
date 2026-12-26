-- AAI-02/03. Keep the original job as the planning leg. Never reopen a terminal root.
begin;
create function private.require_interpretation_release(r uuid) returns void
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
      and not needs_clarification for share;
  if not found or i.cancelled_at is not null or i.expires_at<=clock_timestamp()
    or not exists(select from private.objective_plan_revisions p join private.route_roots t on t.root_id=p.objective_id
      where p.objective_id=r and p.proposal_id=i.admitted_proposal and p.intake_version=i.version
        and p.decision='accepted' and p.plan->>'prompt_digest'=receipt.input_digest
        and p.plan->'continue_after_interpretation'='true'::jsonb
        and t.stopped_at is null and t.expires_at>clock_timestamp()
        and t.graph_planner_digest=p.digest and private.intake_graph_current(i.workspace_id,i.actor_id,r,p.digest)) then
    raise exception 'Review a current unambiguous interpretation first' using errcode='42501';
  end if;
  released:=private.route_release(i.workspace_id,i.actor_id,r);
  if released->>'digest' is distinct from receipt.output_digest
    or encode(sha256(convert_to(released->>'excerpt','UTF8')),'hex') is distinct from receipt.output_digest
    or not ((released->>'excerpt') is json object with unique keys) then
    raise exception 'Interpretation no longer released' using errcode='42501';
  end if;
  for row_data in select value from jsonb_array_elements((released->>'excerpt')::jsonb->'rows') loop
    if row_data->>2 not in ('debugging','coding','mathematics','research','data_analysis','document',
      'writing','creative','reasoning','question') or row_data->4 is distinct from 'false'::jsonb then
      raise exception 'Clarify interpretation before continuation' using errcode='42501';
    end if;
  end loop;
end $$;
revoke all on function private.require_interpretation_release(uuid) from public,anon,authenticated,service_role;

create function private.guard_interpretation_continuation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_op='UPDATE' then
    -- Removal and revocation must always remain possible.
    if not exists(select from jsonb_array_elements(new.graph_authorizations) g
      where g->>'revoked_at' is null and not (old.graph_authorizations @> jsonb_build_array(g))) then
      return new;
    end if;
  elsif new.id=new.root_id then
    return new;
  end if;
  perform private.require_interpretation_release(new.root_id);
  return new;
end $$;
revoke all on function private.guard_interpretation_continuation() from public,anon,authenticated,service_role;
create trigger interpretation_review_gate before update of graph_authorizations on private.route_roots
for each row execute function private.guard_interpretation_continuation();
create trigger interpretation_admission_gate before insert on private.route_legs
for each row execute function private.guard_interpretation_continuation();
commit;

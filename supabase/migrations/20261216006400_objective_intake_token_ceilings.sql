-- Batch 02. Freeze declared intake ceilings in the existing prompt ledger.
begin;
create function private.bind_intake_prompt_budget() returns trigger
language plpgsql security definer set search_path='' as $body$
declare
  intake private.objective_intakes%rowtype;
  job private.durable_jobs%rowtype;
  contract jsonb;
  input_limit_value integer;
  output_limit_value integer;
  required_output integer;
  expected jsonb;
begin
  select * into intake from private.objective_intakes where id=new.id and admitted_proposal is not null;
  if not found then return new; end if;
  select * into job from private.durable_jobs where id=new.id;
  if not found or job.kind is distinct from 'local_chat'
    or (job.workspace_id,job.actor_id) is distinct from (intake.workspace_id,intake.actor_id)
    or intake.intake is null then
    raise exception 'Intake and durable job identity changed' using errcode='42501';
  end if;
  contract:=intake.intake;
  if coalesce(contract->'models','[]'::jsonb)<>'[]'::jsonb
    and not ((contract->'models') ? (new.model_route->>'alias')) then
    raise exception 'Deployment is excluded by the objective' using errcode='42501';
  end if;
  if contract#>>'{ceilings,cpu_millis}' is not null or contract#>>'{ceilings,gpu_millis}' is not null
    or contract#>>'{ceilings,artifact_bytes}' is not null then
    raise exception 'Physical and storage ceilings require separate reviewed admission' using errcode='42501';
  end if;
  if coalesce(contract->'deliverables','[]'::jsonb)='[]'::jsonb
    and coalesce(contract->'constraints','[]'::jsonb)='[]'::jsonb
    and coalesce(contract->'exclusions','[]'::jsonb)='[]'::jsonb and intake.answers='{}'::jsonb then
    if new.prompt is distinct from contract->>'instructions' then
      raise exception 'Original objective changed' using errcode='23505';
    end if;
  else
    expected:=jsonb_build_object('objective',contract->>'instructions','deliverables',contract->'deliverables',
      'constraints',contract->'constraints','exclusions',contract->'exclusions','clarification',intake.answers);
    if new.prompt::jsonb is distinct from expected then
      raise exception 'Objective requirements or clarification changed' using errcode='23505';
    end if;
  end if;
  input_limit_value:=coalesce((contract#>>'{ceilings,local_input_tokens}')::integer,65536);
  required_output:=new.max_output+coalesce((new.agent_policy->>'support_tokens')::integer,0);
  output_limit_value:=coalesce((contract#>>'{ceilings,local_output_tokens}')::integer,required_output);
  if required_output>output_limit_value then
    raise exception 'Local team exceeds the declared output ceiling' using errcode='23505';
  end if;

  insert into private.local_prompt_budgets(root_id,workspace_id,actor_id,input_limit,output_limit)
    values(new.id,job.workspace_id,job.actor_id,input_limit_value,output_limit_value)
    on conflict(root_id) do nothing;
  if not exists(select 1 from private.local_prompt_budgets b where b.root_id=new.id
    and (b.workspace_id,b.actor_id,b.input_limit,b.output_limit) is not distinct from
        (job.workspace_id,job.actor_id,input_limit_value,output_limit_value)) then
    raise exception 'Existing root budget cannot be replaced' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.bind_intake_prompt_budget() from public,anon,authenticated,service_role;
create trigger objective_local_prompt_budget after update of agent_policy on private.local_ai_runs
for each row execute function private.bind_intake_prompt_budget();
commit;

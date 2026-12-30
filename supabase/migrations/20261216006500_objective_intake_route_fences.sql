-- Batch 02. Preserve admitted intake ceilings and privacy on existing route mutations.
begin;

create function private.guard_intake_budget_revision() returns trigger
language plpgsql security definer set search_path='' as $body$
declare admitted uuid;
begin
  if new.input_limit<=old.input_limit and new.output_limit<=old.output_limit then
    return new;
  end if;
  select admitted_proposal into admitted from private.objective_intakes where id=old.root_id;
  if admitted is not null then
    raise exception 'An admitted intake ceiling cannot be increased' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_budget_revision() from public,anon,authenticated,service_role;
create trigger objective_intake_budget_revision before update of input_limit,output_limit on private.local_prompt_budgets
for each row execute function private.guard_intake_budget_revision();

create function private.guard_intake_route_extension() returns trigger
language plpgsql security definer set search_path='' as $body$
declare intake private.objective_intakes%rowtype; used_hosted integer; cap integer;
begin
  select * into intake from private.objective_intakes where id=new.root_id and admitted_proposal is not null;
  if not found then return new; end if;
  if intake.intake is null or intake.cancelled_at is not null or intake.expires_at<=clock_timestamp() then
    raise exception 'The original objective is no longer eligible for admission' using errcode='42501';
  end if;
  if new.hosted_tokens>0 then
    if intake.intake->>'privacy' is distinct from 'review_hosted'
      or intake.intake->'sources' is distinct from '[]'::jsonb then
      raise exception 'The original objective does not authorize this hosted route' using errcode='42501';
    end if;
    cap:=(intake.intake#>>'{ceilings,hosted_tokens}')::integer;
    if cap is not null then
      -- The shared route transaction already holds the root row lock.
      select hosted_reserved into used_hosted from private.route_roots where root_id=new.root_id;
      if used_hosted is null or used_hosted>cap then
        raise exception 'The original hosted token ceiling would be exceeded' using errcode='23505';
      end if;
    end if;
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_route_extension() from public,anon,authenticated,service_role;
create trigger objective_intake_route_extension before insert on private.route_legs
for each row execute function private.guard_intake_route_extension();

commit;

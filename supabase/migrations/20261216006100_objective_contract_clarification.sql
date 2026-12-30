-- Batch 02. Require intake revisions for exact source and contract ambiguities.
begin;
create function private.require_objective_contract_revision() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (new.answers->'source_evidence' is distinct from old.answers->'source_evidence' and new.answers ? 'source_evidence')
    or (new.answers->'objective_conflict' is distinct from old.answers->'objective_conflict' and new.answers ? 'objective_conflict')
  then
    raise exception 'Revise the exact source or conflicting objective requirement' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.require_objective_contract_revision() from public,anon,authenticated,service_role;
create trigger require_objective_contract_revision before update of answers on private.objective_intakes
for each row execute function private.require_objective_contract_revision();
commit;

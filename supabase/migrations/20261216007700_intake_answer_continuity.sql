-- Only carry verbatim answers across non-semantic edits. The old request
-- receipts stay on the earlier revision and cannot authorize new operations.
begin;
create function private.retain_intake_answers() returns trigger
language plpgsql set search_path='' as $body$
begin
  if new.intake is null or old.intake is null or new.version<>old.version+1
    or new.intake-array['deadline','missing_inputs'] is distinct from old.intake-array['deadline','missing_inputs']
    or old.answers='{}'::jsonb then return new; end if;
  select coalesce(jsonb_object_agg(q->>'id',old.answers->(q->>'id')),'{}'::jsonb)
    into new.answers from jsonb_array_elements(new.intake->'missing_inputs') q
    where old.answers ? (q->>'id') and old.intake->'missing_inputs' @> jsonb_build_array(q)
      and q->>'id' not in ('source_evidence','objective_conflict');
  return new;
end
$body$;
revoke all on function private.retain_intake_answers() from public,anon,authenticated,service_role;
create trigger retain_intake_answers before update of intake on private.objective_intakes
for each row execute function private.retain_intake_answers();
commit;

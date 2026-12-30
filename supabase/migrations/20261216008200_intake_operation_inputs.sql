begin;
create or replace function private.guard_intake_media_binding() returns trigger
language plpgsql security definer set search_path='' as $body$
declare facts jsonb; refs jsonb; fact jsonb; g jsonb; sel jsonb; key_name text; v jsonb;
begin
  select p.plan->'media_inputs',i.intake->'sources' into facts,refs from private.objective_intakes i
    join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
    where i.id=new.root_id and i.erased_at is null;
  if not found then return new; end if;
  if old.graph_plan is null and new.graph_plan is not null then
    if (select count(*) from jsonb_array_elements(refs) r where r->>'kind' in ('image','audio','video','attachment'))
      <>coalesce(jsonb_array_length(facts),0) then raise exception 'Missing media measurements' using errcode='23505'; end if;
    for fact in select value from jsonb_array_elements(facts) loop
      if coalesce(fact->>'sha256','') !~ '^[a-f0-9]{64}$' or not exists(
        select from jsonb_array_elements(refs) r where r->>'id'=fact->>'object'
        and r->>'version'=fact->>'version' and r->>'digest'=fact->>'token') then
        raise exception 'Media measurement scope changed' using errcode='23505';
      end if;
    end loop;
  end if;
  for g in select candidate.entry from jsonb_array_elements(new.graph_authorizations) candidate(entry)
    where candidate.entry->>'action'='media' and candidate.entry->>'revoked_at' is null
      and not exists(select from jsonb_array_elements(old.graph_authorizations) prior(entry)
                     where prior.entry=candidate.entry) loop
    sel:=g->'selection';
    if sel#>>'{route,family}'='video-understanding'
      and (coalesce(jsonb_array_length(facts),0)=2) is distinct from (sel->>'caption' is not null) then
      raise exception 'Reviewed sidecar selection changed' using errcode='23505';
    end if;
    foreach key_name in array array['source','caption'] loop
      v:=sel->key_name;
      if v is null or v='null'::jsonb then continue; end if;
      if not exists(select from jsonb_array_elements(facts) f where
        f=jsonb_build_object('object',v->'object','token',v->'token','version',v->'version',
          'size',v->'size','mime',v->'mime','sha256',sel->(key_name||'_sha256'))) then
        raise exception 'Exact reviewed media bytes required' using errcode='42501';
      end if;
    end loop;
  end loop;
  return new;
end
$body$;
revoke all on function private.guard_intake_media_binding() from public,anon,authenticated,service_role;
create function private.validate_objective_inputs() returns trigger
language plpgsql set search_path='' as $body$
declare item jsonb; op jsonb; optional jsonb:='[]'; raw text;
begin
  if new.plan->'blockers' is distinct from '[]'::jsonb then return new; end if;
  for item in select value from jsonb_array_elements(new.plan->'requirements') loop
    if item->'required'='false'::jsonb then optional:=optional||jsonb_build_array(item->>'id');
    elsif exists(select from jsonb_array_elements_text(item->'after') dep where optional ? dep) then
      raise exception 'Required work cannot depend on an optional result' using errcode='22023';
    end if;
    op:=item->'operation';
    if op->>'action'='tool' then
      raw:=op->>'input';
      if raw is null or char_length(raw) not between 1 and 512 or
        op->>'tool' not in ('text_stats','sha256','json_keys','line_diff','media_info') then
        raise exception 'Invalid typed tool input' using errcode='22023';
      end if;
      if op->>'tool'='line_diff' and cardinality(string_to_array(replace(raw,E'\r\n',E'\n'),E'\n--- revised ---\n'))<>2 then
        raise exception 'Two line versions required' using errcode='22023';
      elsif op->>'tool'='json_keys' then
        begin
          if jsonb_typeof(raw::jsonb) is distinct from 'object' then
            raise exception 'Expected a JSON object' using errcode='22023';
          end if;
        exception when invalid_text_representation then
          raise exception 'Expected a JSON object' using errcode='22023';
        end;
      end if;
    end if;
  end loop;
  return new;
end
$body$;
revoke all on function private.validate_objective_inputs() from public,anon,authenticated,service_role;
create trigger validate_objective_inputs before insert on private.objective_plan_revisions
for each row execute function private.validate_objective_inputs();
commit;

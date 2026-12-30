begin;
-- A structural receipt has no authorization semantics. Python independently
-- rejects duplicate JSON keys, invalid tags and changes to the original text.
create table private.interpretation_structures (
  objective_id uuid primary key,
  proposal_id uuid not null,
  intake_version integer not null,
  input_digest text not null,
  output_digest text not null,
  model text not null,
  needs_clarification boolean not null,
  observed_at timestamptz not null default clock_timestamp(),
  foreign key(objective_id,proposal_id) references private.objective_plan_revisions(objective_id,proposal_id) on delete cascade
);
alter table private.interpretation_structures enable row level security;
alter table private.interpretation_structures force row level security;
revoke all on private.interpretation_structures from public,anon,authenticated,service_role;

create function private.erase_interpretation_structure() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.interpretation_structures where objective_id=new.id;
  return new;
end $$;
revoke all on function private.erase_interpretation_structure() from public,anon,authenticated,service_role;
create trigger erase_interpretation_structure after update of erased_at on private.objective_intakes
for each row when (new.erased_at is not null) execute function private.erase_interpretation_structure();

create function public.record_interpretation_structure(p_workspace uuid,p_id uuid,p_version integer,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  evidence jsonb;
  payload jsonb;
  expected jsonb;
  item jsonb;
  dep jsonb;
  parents jsonb;
  idx integer := 0;
  unclear boolean := false;
  observation private.interpretation_structures%rowtype;
begin
  evidence:=public.objective_interpretation_result(p_workspace,p_id,p_version);
  if p_digest is null or evidence->>'digest' is distinct from p_digest or
    encode(sha256(convert_to(evidence->>'excerpt','UTF8')),'hex') is distinct from p_digest then
    return '{}'::jsonb;
  end if;
  select plan->'interpretation'->'outputs' into expected from private.objective_plan_revisions
    where objective_id=p_id and proposal_id=(evidence->>'proposal_id')::uuid;
  payload:=(evidence->>'excerpt')::jsonb;
  if jsonb_typeof(expected) is distinct from 'array' or jsonb_array_length(expected) not between 2 and 6
    or payload->'v' is distinct from '1'::jsonb or payload-'rows'-'v'<>'{}'::jsonb
    or jsonb_typeof(payload->'rows') is distinct from 'array'
    or jsonb_array_length(payload->'rows')<>jsonb_array_length(expected) then return '{}'::jsonb; end if;
  for item in select value from jsonb_array_elements(payload->'rows') loop
    if jsonb_array_length(item)<>5 or jsonb_typeof(item->4)<>'boolean'
      or jsonb_typeof(item->3)<>'array' or jsonb_typeof(item->2)<>'string'
      or expected->idx->>'anchor' is distinct from ('instructions/'||(item->>0)||'/'||(item->>1))
      then return '{}'::jsonb; end if;
    parents:='[]'::jsonb;
    for dep in select value from jsonb_array_elements(item->3) loop
      if jsonb_typeof(dep)<>'number' or dep::text !~ '^[0-5]$' or dep::integer>=idx
        or parents ? (expected->(dep::integer)->>'id')
        or (expected->idx->>'required'='true' and expected->(dep::integer)->>'required'<>'true')
        then return '{}'::jsonb; end if;
      parents:=parents||jsonb_build_array(expected->(dep::integer)->>'id');
    end loop;
    if not (parents @> (expected->idx->'dependencies')) then return '{}'::jsonb; end if;
    unclear:=unclear or (item->>4)::boolean;
    idx:=idx+1;
  end loop;
  insert into private.interpretation_structures(objective_id,proposal_id,intake_version,input_digest,output_digest,model,needs_clarification)
    values(p_id,(evidence->>'proposal_id')::uuid,p_version,evidence->>'input_digest',p_digest,evidence->>'model',unclear)
    on conflict(objective_id) do nothing;
  select * into observation from private.interpretation_structures where objective_id=p_id
    and output_digest=p_digest and intake_version=p_version and proposal_id=(evidence->>'proposal_id')::uuid;
  if not found then return '{}'::jsonb; end if;
  return jsonb_build_object('observed_at',observation.observed_at,'needs_clarification',observation.needs_clarification);
exception when data_exception then return '{}'::jsonb;
end $$;
revoke all on function public.record_interpretation_structure(uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.record_interpretation_structure(uuid,uuid,integer,text) to authenticated;
commit;

-- Continue to enforce knowledge lifecycle and the original route release
-- contract. Settled work is historical fact even if its inputs expire.
begin;
alter function private.route_release(uuid,uuid,uuid) rename to route_release_before_intake_authority;
revoke all on function private.route_release_before_intake_authority(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create function private.route_release(w uuid,a uuid,s uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare released jsonb;
begin
  released:=private.route_release_before_intake_authority(w,a,s);
  if released is null then return null; end if;
  -- Mixed intake references only consume ungrouped evidence. Their source
  -- resolver rejects any route leg before it calls route_source recursively.
  if exists(select 1 from private.route_legs l join private.objective_intakes i on i.id=l.root_id
            where l.id=s and i.workspace_id=w and i.actor_id=a) then
    begin
      if private.intake_leg_current(s) is not true then return null; end if;
    exception when insufficient_privilege or invalid_parameter_value or no_data_found then
      return null;
    end;
  end if;
  return released;
end
$body$;
revoke all on function private.route_release(uuid,uuid,uuid) from public,anon,authenticated,service_role;
commit;

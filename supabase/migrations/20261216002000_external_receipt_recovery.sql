-- Delivery-only recovery of an already authenticated receiver statement.
-- This RPC neither acquires a claim nor contacts the external destination.
create function private.settle_external_receipt(
 w uuid,h text,i uuid,c uuid,dig text,binding text,rid uuid,
 outcome text,observed timestamptz,receipt text
) returns boolean language plpgsql security definer set search_path='' as $$
declare item private.artifact_dispatches%rowtype;
begin
 if not pg_has_role(session_user,'thinkframe_delivery','member') then
   raise exception 'Forbidden' using errcode='42501';
 end if;
 select * into item from private.artifact_dispatches where workspace_id=w and host=h and id=i for update;
 if not found or c is null or binding is null or item.binding_digest is distinct from binding
    or item.digest is distinct from dig or item.external_action is null then
   raise exception 'External delivery binding changed' using errcode='42501';
 end if;
 if item.receipt_id is null then
   if item.state<>'sending' or item.claim is distinct from c then
     raise exception 'Stale external claim' using errcode='23505';
   end if;
   perform private.finish_artifact(i,c,outcome='applied');
 end if;
 -- Existing receipts are returned only on exact identity, timestamp and outcome.
 return private.record_artifact_receipt(w,h,i,dig,binding,rid,outcome,observed,receipt);
end $$;
revoke all on function private.settle_external_receipt(uuid,text,uuid,uuid,text,text,uuid,text,timestamptz,text)
 from public,anon,authenticated,service_role;
grant execute on function private.settle_external_receipt(uuid,text,uuid,uuid,text,text,uuid,text,timestamptz,text)
 to thinkframe_delivery;

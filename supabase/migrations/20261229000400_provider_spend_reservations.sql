revoke execute on function public.authorize_paid_provider_execution(uuid,text,numeric) from authenticated;
alter table private.provider_usage_receipts
  add column request_id uuid,
  add column organization_id uuid,
  add column reservation_usd numeric(10,6),
  add column settlement_status text not null default 'reported'
    check (settlement_status in ('reserved','reported','overrun','unreported')),
  add constraint unique_provider_request unique(user_id,request_id);
update private.provider_usage_receipts r set organization_id=w.organization_id
from public.workspaces w where w.id=r.workspace_id;
create index provider_paid_period on private.provider_usage_receipts(created_at)
  where is_paid_execution;

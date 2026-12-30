begin;
-- Locked historical internal statements only. Neither commercial entitlements
-- nor collection instructions are represented here.
create table private.reporting_documents (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  month text not null check(month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  id uuid not null unique default gen_random_uuid(),
  subscription_revision integer not null,
  issued_at timestamptz not null default clock_timestamp(),
  issued_by uuid references auth.users on delete set null,
  summary jsonb not null check(summary->>'cost_status'='zero_verified' and summary->>'month'=month),
  primary key(workspace_id,month),
  foreign key(workspace_id,subscription_revision)
    references private.workspace_statement_subscriptions on delete cascade
);
alter table private.reporting_documents enable row level security;
alter table private.reporting_documents force row level security;
revoke all on private.reporting_documents from public,anon,authenticated,service_role;
create function private.reporting_documents_impl(p_workspace uuid,p_revision integer,p_enabled boolean,p_month text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; entry jsonb; doc uuid; actor uuid:=auth.uid();
begin
  if p_month is not null then
    if p_enabled is not null or p_revision is null or current_setting('app.thinkframe_statement_writes',true) is distinct from 'on'
      or not exists(select from public.workspace_members where workspace_id=p_workspace and user_id=actor
        and status='active' and role='owner' for share) then
      raise exception 'Forbidden' using errcode='42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
    report:=private.workspace_statement_impl(p_workspace,null,null);
    if report->'enabled' is distinct from 'true'::jsonb or (report->>'revision')::integer<>p_revision
      or p_month>=to_char(clock_timestamp() at time zone 'UTC','YYYY-MM') then
      raise exception 'Subscription or period changed' using errcode='23505';
    end if;
    select row_data into entry from jsonb_array_elements(report->'statements') row_data
      where row_data->>'month'=p_month;
    if not found then raise exception 'No verified receipts' using errcode='22023'; end if;
    insert into private.reporting_documents(workspace_id,month,subscription_revision,issued_by,summary)
      values(p_workspace,p_month,p_revision,actor,entry) on conflict do nothing returning id into doc;
    if doc is not null then
      insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
        values(actor,p_workspace,'reporting.document.issued',jsonb_build_object('document_id',doc,'month',p_month));
    end if;
  else
    report:=private.workspace_statement_impl(p_workspace,p_revision,p_enabled);
    if p_revision is not null then
      insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
        values(actor,p_workspace,'reporting.subscription.changed',jsonb_build_object('revision',p_revision+1,'enabled',p_enabled));
    end if;
  end if;
  return report||jsonb_build_object('current_month',to_char(clock_timestamp() at time zone 'UTC','YYYY-MM'),
    'documents',coalesce((select jsonb_agg(to_jsonb(d) order by month desc) from (
      select id,month,issued_at,subscription_revision,summary from private.reporting_documents
      where workspace_id=p_workspace order by month desc limit 120) d),'[]'));
end $$;
create function public.reporting_documents(p_workspace uuid,p_revision integer,p_enabled boolean,p_month text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.reporting_documents_impl(p_workspace,p_revision,p_enabled,p_month)
$$;
revoke all on function private.reporting_documents_impl(uuid,integer,boolean,text),public.reporting_documents(uuid,integer,boolean,text)
  from public,anon,authenticated,service_role;
grant execute on function private.reporting_documents_impl(uuid,integer,boolean,text),public.reporting_documents(uuid,integer,boolean,text)
  to authenticated;
commit;

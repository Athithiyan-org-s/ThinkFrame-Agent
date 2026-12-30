begin;
-- Platform actions can reference a workspace without becoming workspace
-- activity. Keep existing role predicates for ordinary tenant events.
create policy platform_audit_private on public.audit_events as restrictive
  for select to authenticated using (event_type not like 'admin.%');
create index if not exists platform_audit_cursor on public.audit_events(created_at desc,id desc);
commit;

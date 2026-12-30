-- Preserve audit history if a workspace is removed; detach the tenant reference instead.
alter table public.audit_events drop constraint if exists audit_events_workspace_id_fkey;
alter table public.audit_events add constraint audit_events_workspace_id_fkey
  foreign key (workspace_id) references public.workspaces(id) on delete set null deferrable initially deferred;

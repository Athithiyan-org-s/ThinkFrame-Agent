-- Shared audit storage and least-privilege read policy. Event producers are added by later phases.
create table if not exists public.audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid references auth.users(id) on delete set null,
  workspace_id uuid references public.workspaces(id) on delete cascade deferrable initially deferred,
  event_type text not null,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now()
);
create index if not exists audit_events_workspace_created_idx on public.audit_events(workspace_id,created_at desc);
create index if not exists audit_events_actor_created_idx on public.audit_events(actor_user_id,created_at desc);
alter table public.audit_events enable row level security;
alter table public.audit_events force row level security;
revoke all on public.audit_events from anon, public, authenticated;
grant select on public.audit_events to authenticated;
drop policy if exists audit_events_read_admins on public.audit_events;
create policy audit_events_read_admins on public.audit_events for select to authenticated
using (workspace_id is not null and (select private.has_workspace_role(workspace_id,array['owner','admin']::text[])));

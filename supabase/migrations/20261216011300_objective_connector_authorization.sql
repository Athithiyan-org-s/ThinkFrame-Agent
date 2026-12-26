-- Track connector-specific authorization and quota observation.
-- Authorization records which connector operations are authorized for a
-- workspace/actor, and quota tracks observed usage against limits.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_connector_authorization (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    connector_id text not null,
    operation_id text not null,
    authorized boolean not null default false,
    authorization_reason text not null default '',
    quota_limit bigint,
    quota_used bigint not null default 0,
    quota_remaining bigint not null default 0,
    observed_at timestamptz not null default statement_timestamp(),
    expires_at timestamptz
);

alter table private.objective_connector_authorization
    add constraint objective_connector_authorization_workspace_fkey
    foreign key (workspace_id) references private.workspaces(id);

create index if not exists objective_connector_authorization_workspace_idx
    on private.objective_connector_authorization(workspace_id, actor_id, connector_id);

create index if not exists objective_connector_authorization_operation_idx
    on private.objective_connector_authorization(connector_id, operation_id);

alter table private.objective_connector_authorization enable row level security;
create policy objective_connector_authorization_owner_policy on private.objective_connector_authorization
    for all to authenticated
    using (actor_id = auth.uid());

commit;

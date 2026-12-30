-- ThinkFrame AI Admin v7.0 Base Schema (8 roles, 31 permissions, bootstrap state, API keys, feature config, maintenance)

create table if not exists private.admin_roles (
  role_key text primary key,
  display_name text not null,
  description text not null,
  rank integer not null check (rank >= 0),
  created_at timestamptz not null default now()
);

create table if not exists private.admin_permissions (
  permission_key text primary key,
  category text not null,
  description text not null
);

create table if not exists private.admin_role_permissions (
  role_key text not null references private.admin_roles(role_key) on delete cascade,
  permission_key text not null references private.admin_permissions(permission_key) on delete cascade,
  primary key (role_key, permission_key)
);

create table if not exists private.admin_role_assignments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role_key text not null references private.admin_roles(role_key),
  organization_id uuid references public.organizations(id) on delete cascade,
  workspace_id uuid references public.workspaces(id) on delete cascade,
  assigned_by uuid references auth.users(id),
  suspended_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists idx_admin_role_assignments_unique_active
  on private.admin_role_assignments (
    user_id,
    role_key,
    coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(workspace_id, '00000000-0000-0000-0000-000000000000'::uuid)
  )
  where revoked_at is null;

create table if not exists public.admin_bootstrap_state (
  id boolean primary key default true check (id),
  initialized boolean not null default false,
  owner_user_id uuid references auth.users(id),
  owner_email text,
  initialized_at timestamptz
);

insert into public.admin_bootstrap_state (id, initialized)
values (true, false)
on conflict (id) do nothing;

create table if not exists private.admin_api_keys (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  key_prefix text not null,
  key_hash text not null unique,
  scopes text[] not null default '{}',
  organization_id uuid references public.organizations(id) on delete cascade,
  workspace_id uuid references public.workspaces(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  rotated_from_id uuid references private.admin_api_keys(id),
  revoked_at timestamptz,
  expires_at timestamptz,
  last_used_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists private.admin_feature_configs (
  id uuid primary key default gen_random_uuid(),
  scope_type text not null check (scope_type in ('global', 'organization', 'workspace', 'user', 'client', 'role')),
  scope_id text not null default 'global',
  client_type text not null default 'all' check (client_type in ('all', 'web', 'desktop', 'android', 'ios', 'admin')),
  role_key text not null default 'all',
  config_key text not null,
  config_value jsonb not null default '{}'::jsonb,
  enabled boolean not null default true,
  version integer not null default 1 check (version >= 1),
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  unique (scope_type, scope_id, client_type, role_key, config_key)
);

create table if not exists private.admin_maintenance_state (
  id boolean primary key default true check (id),
  maintenance_mode boolean not null default false,
  draining boolean not null default false,
  reason text not null default '',
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now()
);

insert into private.admin_maintenance_state (id, maintenance_mode, draining)
values (true, false, false)
on conflict (id) do nothing;

-- Seed 8 administrative roles
insert into private.admin_roles (role_key, display_name, description, rank) values
  ('owner', 'Owner', 'Full platform ownership including initial bootstrap and final-owner governance', 100),
  ('super_admin', 'Super Admin', 'Full administrative control across tenants, security, models, and operations', 90),
  ('security_admin', 'Security Admin', 'RBAC, MFA, API keys, SSRF policy, and audit governance', 80),
  ('ops_admin', 'Operations Admin', 'Infrastructure telemetry, workers, maintenance, and release controls', 70),
  ('model_admin', 'Model Admin', 'Local llama.cpp models, GPU/VRAM leases, Hugging Face, and provider routing', 60),
  ('billing_admin', 'Billing & Quota Admin', 'Usage receipts, free-tier quotas, and organization entitlements', 50),
  ('auditor', 'Auditor', 'Read-only access to audit events, execution evidence, and diagnostics', 30),
  ('viewer', 'Viewer', 'Read-only dashboard and telemetry visibility', 10)
on conflict (role_key) do update set
  display_name = excluded.display_name,
  description = excluded.description,
  rank = excluded.rank;

-- Seed 31 granular permissions
insert into private.admin_permissions (permission_key, category, description) values
  ('dashboard.read', 'dashboard', 'View administrative overview and operational diagnostics'),
  ('telemetry.read', 'telemetry', 'View CPU, RAM, GPU, VRAM, and service health telemetry'),
  ('users.read', 'users', 'Inspect user profiles, memberships, and MFA status'),
  ('users.manage', 'users', 'Suspend, reactivate, and revoke user sessions'),
  ('roles.assign', 'rbac', 'Assign or revoke administrative roles within authorized scope'),
  ('workspaces.read', 'workspaces', 'Inspect organizations, workspaces, and entitlements'),
  ('workspaces.manage', 'workspaces', 'Update workspace settings and entitlements'),
  ('objectives.read', 'aai', 'Inspect autonomous objectives, plans, and execution evidence'),
  ('objectives.execute', 'aai', 'Start, pause, resume, and retry autonomous objectives'),
  ('objectives.cancel', 'aai', 'Cancel active autonomous objective executions'),
  ('agents.read', 'agents', 'Inspect agents, versions, teams, and runs'),
  ('agents.manage', 'agents', 'Create, edit, configure, and execute agents and teams'),
  ('agents.cancel', 'agents', 'Cancel active agent and team executions'),
  ('workflows.read', 'workflows', 'Inspect workflow definitions, schedules, and executions'),
  ('workflows.manage', 'workflows', 'Create, activate, execute, and cancel workflows'),
  ('approvals.decide', 'approvals', 'Approve or reject gated execution requests'),
  ('models.read', 'models', 'Inspect local GGUF models, VRAM estimates, and provider catalogs'),
  ('models.manage', 'models', 'Load, unload, download, and configure local llama.cpp models'),
  ('gpu.manage', 'gpu', 'Manage CUDA leases, eviction, and GPU admission policies'),
  ('providers.read', 'providers', 'View provider health, rate-limit, and cooldown state'),
  ('providers.manage', 'providers', 'Configure free provider adapters and cooldown recovery'),
  ('knowledge.read', 'knowledge', 'Inspect knowledge collections, documents, and indexing status'),
  ('knowledge.manage', 'knowledge', 'Trigger knowledge ingestion, reindexing, and cancellation'),
  ('usage.read', 'usage', 'View token, request, and GPU execution receipts'),
  ('features.read', 'features', 'View cross-client feature configurations'),
  ('features.manage', 'features', 'Mutate versioned cross-client feature flags and rollbacks'),
  ('api_keys.read', 'security', 'Inspect administrative API key metadata'),
  ('api_keys.rotate', 'security', 'Create, rotate, and revoke administrative API keys'),
  ('audit.read', 'security', 'Read redacted audit events and security logs'),
  ('maintenance.manage', 'operations', 'Toggle maintenance mode, workload draining, and worker recovery'),
  ('releases.manage', 'operations', 'Inspect release history and trigger authorized service reloads')
on conflict (permission_key) do update set
  category = excluded.category,
  description = excluded.description;

-- Map permissions to roles
insert into private.admin_role_permissions (role_key, permission_key)
select 'owner', permission_key from private.admin_permissions
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'super_admin', permission_key from private.admin_permissions
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'security_admin', permission_key from private.admin_permissions
where permission_key in (
  'dashboard.read', 'telemetry.read', 'users.read', 'users.manage', 'roles.assign',
  'workspaces.read', 'approvals.decide', 'api_keys.read', 'api_keys.rotate', 'audit.read'
)
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'ops_admin', permission_key from private.admin_permissions
where permission_key in (
  'dashboard.read', 'telemetry.read', 'workspaces.read', 'objectives.read', 'objectives.cancel',
  'agents.read', 'agents.cancel', 'workflows.read', 'models.read', 'gpu.manage',
  'providers.read', 'features.read', 'features.manage', 'audit.read', 'maintenance.manage', 'releases.manage'
)
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'model_admin', permission_key from private.admin_permissions
where permission_key in (
  'dashboard.read', 'telemetry.read', 'models.read', 'models.manage', 'gpu.manage',
  'providers.read', 'providers.manage', 'knowledge.read', 'knowledge.manage', 'usage.read'
)
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'billing_admin', permission_key from private.admin_permissions
where permission_key in (
  'dashboard.read', 'workspaces.read', 'workspaces.manage', 'usage.read', 'providers.read', 'audit.read'
)
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'auditor', permission_key from private.admin_permissions
where permission_key in (
  'dashboard.read', 'telemetry.read', 'users.read', 'workspaces.read', 'objectives.read',
  'agents.read', 'workflows.read', 'models.read', 'providers.read', 'knowledge.read',
  'usage.read', 'features.read', 'api_keys.read', 'audit.read'
)
on conflict do nothing;

insert into private.admin_role_permissions (role_key, permission_key)
select 'viewer', permission_key from private.admin_permissions
where permission_key in ('dashboard.read', 'telemetry.read', 'models.read', 'providers.read')
on conflict do nothing;

-- Enable RLS on all admin tables
alter table private.admin_roles enable row level security;
alter table private.admin_permissions enable row level security;
alter table private.admin_role_permissions enable row level security;
alter table private.admin_role_assignments enable row level security;
alter table public.admin_bootstrap_state enable row level security;
alter table private.admin_api_keys enable row level security;
alter table private.admin_feature_configs enable row level security;
alter table private.admin_maintenance_state enable row level security;

revoke all on public.admin_bootstrap_state from public, anon, authenticated;
grant select on public.admin_bootstrap_state to service_role;

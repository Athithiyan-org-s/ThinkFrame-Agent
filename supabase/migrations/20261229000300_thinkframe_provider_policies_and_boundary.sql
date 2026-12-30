-- ThinkFrame v8.0 Optional Paid Provider Policy, BYOK Credentials, Usage Receipts & Fail-Closed Budget Gate

create table if not exists private.provider_routing_policies (
  id uuid primary key default gen_random_uuid(),
  scope_type text not null check (scope_type in ('platform', 'organization', 'workspace', 'user')),
  scope_id text not null,
  default_mode text not null default 'free_local' check (default_mode in ('free_local', 'free_cloud', 'hybrid', 'paid_authorized')),
  paid_enabled boolean not null default false,
  explicit_consent_at timestamptz,
  explicit_consent_by uuid references auth.users(id),
  allow_fallback_to_paid boolean not null default false,
  daily_spend_limit_usd numeric(10, 4) not null default 0 check (daily_spend_limit_usd >= 0),
  monthly_spend_limit_usd numeric(10, 4) not null default 0 check (monthly_spend_limit_usd >= 0),
  allowed_providers text[] not null default array['local_llama_cpp', 'gemini_free'],
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  unique (scope_type, scope_id)
);

insert into private.provider_routing_policies (
  scope_type, scope_id, default_mode, paid_enabled, allow_fallback_to_paid,
  daily_spend_limit_usd, monthly_spend_limit_usd, allowed_providers
)
values (
  'platform', 'global', 'free_local', false, false, 0, 0,
  array['local_llama_cpp', 'gemini_free']
)
on conflict (scope_type, scope_id) do nothing;

create table if not exists private.provider_byok_credentials (
  id uuid primary key default gen_random_uuid(),
  scope_type text not null check (scope_type in ('platform', 'user')),
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  provider_key text not null check (provider_key in ('openai', 'anthropic', 'gemini', 'openrouter', 'huggingface', 'compatible')),
  label text not null,
  secret_ciphertext text not null,
  secret_last4 text not null,
  is_paid boolean not null default false,
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists private.provider_usage_receipts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  workspace_id uuid references public.workspaces(id) on delete set null,
  provider_key text not null,
  model_id text not null,
  is_paid_execution boolean not null default false,
  input_tokens integer not null default 0 check (input_tokens >= 0),
  output_tokens integer not null default 0 check (output_tokens >= 0),
  estimated_cost_usd numeric(10, 6) not null default 0 check (estimated_cost_usd >= 0),
  created_at timestamptz not null default now()
);

alter table private.provider_routing_policies enable row level security;
alter table private.provider_byok_credentials enable row level security;
alter table private.provider_usage_receipts enable row level security;

create or replace function public.authorize_paid_provider_execution(
  p_user_id uuid,
  p_provider_key text,
  p_estimated_cost_usd numeric
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_platform private.provider_routing_policies%rowtype;
  v_user private.provider_routing_policies%rowtype;
  v_effective private.provider_routing_policies%rowtype;
  v_daily_spend numeric := 0;
  v_monthly_spend numeric := 0;
begin
  if p_user_id is null or coalesce(trim(p_provider_key), '') = '' or coalesce(p_estimated_cost_usd, -1) < 0 then
    return jsonb_build_object('authorized', false, 'reason', 'Invalid paid provider authorization request');
  end if;

  select * into v_platform
  from private.provider_routing_policies
  where scope_type = 'platform' and scope_id = 'global';

  select * into v_user
  from private.provider_routing_policies
  where scope_type = 'user' and scope_id = p_user_id::text;

  if v_user.id is not null then
    v_effective := v_user;
  else
    v_effective := v_platform;
  end if;

  if v_effective.id is null or not v_effective.paid_enabled or v_effective.explicit_consent_at is null then
    return jsonb_build_object('authorized', false, 'reason', 'Paid provider execution is disabled or lacks explicit consent');
  end if;

  if not (p_provider_key = any(v_effective.allowed_providers)) then
    return jsonb_build_object('authorized', false, 'reason', 'Provider not in authorized allowlist');
  end if;

  select
    coalesce(sum(estimated_cost_usd) filter (where created_at >= date_trunc('day', now())), 0),
    coalesce(sum(estimated_cost_usd) filter (where created_at >= date_trunc('month', now())), 0)
  into v_daily_spend, v_monthly_spend
  from private.provider_usage_receipts
  where is_paid_execution = true
    and (v_user.id is null or user_id = p_user_id);

  if (v_daily_spend + p_estimated_cost_usd) > v_effective.daily_spend_limit_usd then
    return jsonb_build_object('authorized', false, 'reason', 'Daily paid spend limit exceeded');
  end if;

  if (v_monthly_spend + p_estimated_cost_usd) > v_effective.monthly_spend_limit_usd then
    return jsonb_build_object('authorized', false, 'reason', 'Monthly paid spend limit exceeded');
  end if;

  return jsonb_build_object(
    'authorized', true,
    'daily_remaining_usd', v_effective.daily_spend_limit_usd - (v_daily_spend + p_estimated_cost_usd),
    'monthly_remaining_usd', v_effective.monthly_spend_limit_usd - (v_monthly_spend + p_estimated_cost_usd)
  );
end;
$$;

revoke all on function public.authorize_paid_provider_execution(uuid, text, numeric) from public, anon;
grant execute on function public.authorize_paid_provider_execution(uuid, text, numeric) to authenticated, service_role;

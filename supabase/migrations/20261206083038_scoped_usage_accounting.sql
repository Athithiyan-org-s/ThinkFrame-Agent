-- Caller-scoped reporting over the existing durable reservation lifecycle.
-- The public entry point is invoker-only. The private definer is intentionally
-- narrow: current caller authorization, fixed projection, bounded reads.
-- No ordinary caller gains direct access to account, credential or quota tables.

create index ai_free_reservations_workspace_cursor_idx
  on public.ai_free_quota_reservations(workspace_id, reserved_at desc, request_id desc);

create function private.read_ai_workspace_usage_impl(
  p_workspace_id uuid, p_organization_id uuid,
  p_from timestamptz, p_to timestamptz, p_limit integer,
  p_before_reserved_at timestamptz, p_before_id uuid
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_count bigint;
  v_result jsonb;
begin
  if v_actor is null or not exists (
    select 1
    from public.workspaces w
    join public.workspace_members m on m.workspace_id = w.id
    where w.id = p_workspace_id and m.user_id = v_actor
      and m.status = 'active' and m.role in ('owner', 'admin')
      and (p_organization_id is null or
           (w.kind = 'organization' and w.organization_id = p_organization_id))
  ) then
    raise exception 'Forbidden' using errcode = '42501';
  end if;

  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
    or p_to <= p_from or p_to - p_from > interval '31 days'
    or p_limit is null or p_limit not between 1 and 100
    or (p_before_reserved_at is null) <> (p_before_id is null)
    or (p_before_reserved_at is not null and
        (not isfinite(p_before_reserved_at) or p_before_reserved_at < p_from or p_before_reserved_at >= p_to))
  then
    raise exception 'Invalid usage filters' using errcode = '22023';
  end if;

  -- Counts are exact within a bounded reservation-origin cohort; they are
  -- current lifecycle states, not transition-event counts or historical as-of
  -- snapshots. Never silently truncate a larger cohort.
  with scoped as materialized (
    select q.request_id, q.reserved_at, q.lifecycle_updated_at, q.execution_state,
           case when q.execution_state = 'settled' then q.input_tokens end as input_tokens,
           case when q.execution_state = 'settled' then q.output_tokens end as output_tokens,
           case when q.execution_state = 'settled' then q.total_tokens end as total_tokens,
           case when q.execution_state = 'settled' then q.cost_status else 'unknown' end as cost_status
    from public.ai_free_quota_reservations q
    where q.workspace_id = p_workspace_id and q.reserved_at >= p_from and q.reserved_at < p_to
    order by q.reserved_at desc, q.request_id desc
    limit 10001
  ), totals as (
    select count(*) as total,
      count(*) filter (where execution_state = 'legacy_reserved') as legacy_reserved,
      count(*) filter (where execution_state = 'reserved') as reserved,
      count(*) filter (where execution_state = 'claimed') as claimed,
      count(*) filter (where execution_state = 'cancelled') as cancelled,
      count(*) filter (where execution_state = 'expired') as expired,
      count(*) filter (where execution_state = 'ambiguous') as ambiguous,
      count(*) filter (where execution_state = 'settled') as settled,
      sum(input_tokens) as input_tokens, sum(output_tokens) as output_tokens,
      sum(total_tokens) as total_tokens
    from scoped
  ), candidates as materialized (
    select * from scoped
    where p_before_reserved_at is null or
      (reserved_at, request_id) < (p_before_reserved_at, p_before_id)
    order by reserved_at desc, request_id desc limit p_limit + 1
  ), page as materialized (
    select * from candidates order by reserved_at desc, request_id desc limit p_limit
  )
  select totals.total, jsonb_build_object(
    'workspace_id', p_workspace_id,
    'organization_id', p_organization_id,
    'from_reserved_at', p_from,
    'to_reserved_at', p_to,
    'counts', jsonb_build_object(
      'total', totals.total, 'legacy_reserved', totals.legacy_reserved,
      'reserved', totals.reserved, 'claimed', totals.claimed,
      'cancelled', totals.cancelled, 'expired', totals.expired,
      'ambiguous', totals.ambiguous, 'settled', totals.settled
    ),
    'settled_usage', case when totals.settled > 0 then jsonb_build_object(
      'input_tokens', totals.input_tokens::text,
      'output_tokens', totals.output_tokens::text,
      'total_tokens', totals.total_tokens::text,
      'cost_status', 'zero_reported'
    ) else null end,
    -- The existing account-wide cap is not a workspace allocation. Do not
    -- expose cross-workspace account usage or mislabel a global cap.
    'quota_limit', null,
    'history', (select coalesce(jsonb_agg(jsonb_build_object(
      'request_id', request_id, 'reserved_at', reserved_at,
      'lifecycle_updated_at', lifecycle_updated_at, 'execution_state', execution_state,
      'input_tokens', input_tokens::text, 'output_tokens', output_tokens::text,
      'total_tokens', total_tokens::text, 'cost_status', cost_status
    ) order by reserved_at desc, request_id desc), '[]'::jsonb) from page),
    'next_cursor', case when (select count(*) from candidates) > p_limit then
      (select jsonb_build_object('reserved_at', reserved_at, 'id', request_id)
       from page order by reserved_at, request_id limit 1)
      else null end
  ) into v_count, v_result from totals;

  if v_count > 10000 then
    raise exception 'Narrow the usage date range' using errcode = '22023';
  end if;
  return v_result;
end;
$$;

revoke all on function private.read_ai_workspace_usage_impl(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)
  from public, anon, authenticated, service_role;
grant execute on function private.read_ai_workspace_usage_impl(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)
  to authenticated;

create function public.read_ai_workspace_usage(
  p_workspace_id uuid, p_organization_id uuid,
  p_from timestamptz, p_to timestamptz, p_limit integer,
  p_before_reserved_at timestamptz, p_before_id uuid
) returns jsonb
language sql stable security invoker set search_path = ''
as $$
  select private.read_ai_workspace_usage_impl(p_workspace_id, p_organization_id,
    p_from, p_to, p_limit, p_before_reserved_at, p_before_id)
$$;

revoke all on function public.read_ai_workspace_usage(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.read_ai_workspace_usage(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)
  to authenticated;

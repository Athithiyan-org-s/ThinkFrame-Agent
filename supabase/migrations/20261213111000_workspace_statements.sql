begin;
-- Subscription to an internal monthly reporting service only. It confers no
-- entitlement to inference and cannot represent a paid plan or invoice.
create table private.workspace_statement_subscriptions (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  revision integer not null check (revision>0),
  enabled boolean not null,
  changed_at timestamptz not null default clock_timestamp(),
  changed_by uuid references auth.users(id) on delete set null,
  primary key(workspace_id,revision)
);
alter table private.workspace_statement_subscriptions enable row level security;
alter table private.workspace_statement_subscriptions force row level security;
revoke all on private.workspace_statement_subscriptions from public,anon,authenticated,service_role;

create function private.workspace_statement_impl(p_workspace uuid,p_revision integer,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); member_role text; revision_now integer; active boolean;
  month_start timestamp:=date_trunc('month',clock_timestamp() at time zone 'UTC');
begin
  select role::text into member_role from public.workspace_members
    where workspace_id=p_workspace and user_id=actor and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_revision is not null then
    if member_role<>'owner' or p_enabled is null
      or current_setting('app.thinkframe_statement_writes',true) is distinct from 'on' then
      raise exception 'Forbidden' using errcode='42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
  end if;
  select revision,enabled into revision_now,active from private.workspace_statement_subscriptions
    where workspace_id=p_workspace order by revision desc limit 1;
  revision_now:=coalesce(revision_now,0);
  if p_revision is not null then
    if p_revision<>revision_now then raise exception 'Subscription changed' using errcode='23505'; end if;
    revision_now:=revision_now+1;
    active:=p_enabled;
    insert into private.workspace_statement_subscriptions(workspace_id,revision,enabled,changed_by)
      values(p_workspace,revision_now,active,actor);
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'revision',revision_now,
    'enabled',coalesce(active,false),'can_edit',member_role='owner' and
      coalesce(current_setting('app.thinkframe_statement_writes',true)='on',false),
    'statements',case when active then coalesce((
      select jsonb_agg(to_jsonb(s) order by s.month desc) from (
        select to_char(r.recorded_at at time zone 'UTC','YYYY-MM') as month,
          count(*) as receipts,sum(r.input_tokens)::text as input_tokens,
          sum(r.output_tokens)::text as output_tokens,sum(r.total_tokens)::text as total_tokens,
          'zero_verified'::text as cost_status
        from private.gemini_zero_cost_receipts r
        join public.ai_free_quota_reservations q on q.request_id=r.request_id and q.reconciliation_id=r.id
          and q.account_id=r.account_id and q.credential_id=r.credential_id
          and (q.input_tokens,q.output_tokens,q.total_tokens)=(r.input_tokens,r.output_tokens,r.total_tokens)
        where q.workspace_id=p_workspace and q.execution_state='settled' and q.cost_status='zero_verified'
          and r.recorded_at>=(month_start-interval '11 months') at time zone 'UTC'
          and r.recorded_at<=clock_timestamp()
        group by 1) s),'[]'::jsonb) else '[]'::jsonb end);
end $$;
create function public.workspace_statement(p_workspace uuid,p_revision integer,p_enabled boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.workspace_statement_impl(p_workspace,p_revision,p_enabled)
$$;
revoke all on function private.workspace_statement_impl(uuid,integer,boolean), public.workspace_statement(uuid,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.workspace_statement_impl(uuid,integer,boolean), public.workspace_statement(uuid,integer,boolean)
  to authenticated;
commit;

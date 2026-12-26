begin;
-- Owner-authored commercial scenarios. No provider rate, collection mandate,
-- subscription activation, payment status or execution entitlement exists here.
create table private.workspace_quotes (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces on delete cascade,
  statement_id uuid not null references private.reporting_documents(id) on delete cascade,
  issued_by uuid references auth.users on delete set null,
  issued_at timestamptz not null default clock_timestamp(),
  plan_name text not null check(length(btrim(plan_name)) between 1 and 80 and plan_name !~ '[[:cntrl:]]'),
  currency text not null check(currency in ('USD','EUR','GBP','INR')),
  seats integer not null check(seats between 1 and 100000),
  monthly_unit_minor integer not null check(monthly_unit_minor between 0 and 100000000),
  estimate_minor bigint generated always as (seats::bigint*monthly_unit_minor) stored,
  voided_at timestamptz,
  voided_by uuid references auth.users on delete set null
);
alter table private.workspace_quotes enable row level security;
alter table private.workspace_quotes force row level security;
revoke all on private.workspace_quotes from public,anon,authenticated,service_role;
create index quote_history on private.workspace_quotes(workspace_id,issued_at desc);
create unique index current_quote on private.workspace_quotes(workspace_id,statement_id) where voided_at is null;

create function private.quoted_statements_impl(p_workspace uuid,p_revision integer,p_enabled boolean,p_month text,p_quote jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; actor uuid:=auth.uid(); doc uuid; target uuid; event text;
begin
  if p_quote is null then
    report:=private.reporting_documents_impl(p_workspace,p_revision,p_enabled,p_month);
  else
    if p_enabled is not null or p_month is not null or p_revision is null
       or current_setting('app.thinkframe_statement_writes',true) is distinct from 'on'
       or p_quote->'consent' is distinct from 'true'::jsonb or not exists(
         select from public.workspace_members where workspace_id=p_workspace and user_id=actor
           and role='owner' and status='active' for share) then
      raise exception 'Forbidden' using errcode='42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
    report:=private.reporting_documents_impl(p_workspace,null,null,null);
    if (report->>'revision')::integer<>p_revision then
      raise exception 'Subscription changed' using errcode='23505';
    end if;
    target:=(p_quote->>'id')::uuid;
    if p_quote->>'action'='create' and report->'enabled'='true'::jsonb then
      doc:=(p_quote->>'statement_id')::uuid;
      if not exists(select from private.reporting_documents where id=doc and workspace_id=p_workspace)
          or (select count(*) from private.workspace_quotes where workspace_id=p_workspace)>=500 then
        raise exception 'Statement unavailable' using errcode='22023';
      end if;
      insert into private.workspace_quotes(id,workspace_id,statement_id,issued_by,plan_name,currency,seats,monthly_unit_minor)
        values(target,p_workspace,doc,actor,btrim(p_quote->>'plan_name'),p_quote->>'currency',
          (p_quote->>'seats')::integer,(p_quote->>'monthly_unit_minor')::integer);
      event:='billing.quote.created';
    elsif p_quote->>'action'='void' then
      update private.workspace_quotes set voided_at=clock_timestamp(),voided_by=actor
        where workspace_id=p_workspace and id=target and voided_at is null;
      if not found then raise exception 'Quote unavailable' using errcode='23505'; end if;
      event:='billing.quote.voided';
    else
      raise exception 'Invalid quote' using errcode='22023';
    end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,event,jsonb_build_object('quote_id',target));
  end if;
  return report||jsonb_build_object('quotes',coalesce((select jsonb_agg(
      (to_jsonb(q)-'issued_by'-'voided_by')||jsonb_build_object('amount_due_minor',0,'kind','internal_pro_forma')
      order by q.issued_at desc) from private.workspace_quotes q where q.workspace_id=p_workspace),'[]'::jsonb));
end $$;
create function public.quoted_statements(p_workspace uuid,p_revision integer,p_enabled boolean,p_month text,p_quote jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select private.quoted_statements_impl(p_workspace,p_revision,p_enabled,p_month,p_quote)
$$;
revoke all on function public.quoted_statements(uuid,integer,boolean,text,jsonb),
  private.quoted_statements_impl(uuid,integer,boolean,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.quoted_statements(uuid,integer,boolean,text,jsonb),
  private.quoted_statements_impl(uuid,integer,boolean,text,jsonb) to authenticated;
commit;

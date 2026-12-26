-- After reporting documents, quotes and compute admission. Internal accounting
-- only. No processor, payable balance, provider price or execution privilege.
begin;
create table private.billing_events (
  workspace_id uuid not null references public.workspaces on delete cascade,
  revision integer not null check(revision>0),
  id uuid not null unique,
  actor uuid references auth.users on delete set null,
  action text not null check(action in ('subscribe','cancel','draft','issue','void')),
  request_hash bytea not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key(workspace_id,revision)
);
create table private.billing_plans (
  workspace_id uuid not null,
  revision integer not null,
  quote_id uuid references private.workspace_quotes(id),
  tax_label text check(length(tax_label) between 1 and 80 and tax_label !~ '[[:cntrl:]]'),
  tax_bps integer check(tax_bps between 0 and 10000),
  rate_minor integer check(rate_minor between 0 and 100000000),
  primary key(workspace_id,revision),
  foreign key(workspace_id,revision) references private.billing_events on delete cascade,
  check((quote_id is null and tax_label is null and tax_bps is null and rate_minor is null) or
        (quote_id is not null and tax_label is not null and tax_bps is not null and rate_minor is not null))
);
create table private.workspace_invoices (
  id uuid primary key,
  workspace_id uuid not null,
  plan_revision integer not null,
  document_id uuid not null references private.reporting_documents(id) on delete cascade,
  snapshot jsonb not null,
  state text not null default 'draft' check(state in ('draft','issued','void')),
  created_at timestamptz not null default clock_timestamp(),
  issued_at timestamptz, voided_at timestamptz,
  foreign key(workspace_id,plan_revision) references private.billing_plans on delete cascade
);
create unique index live_invoice_document on private.workspace_invoices(workspace_id,document_id) where state<>'void';
alter table private.billing_events enable row level security;
alter table private.billing_events force row level security;
alter table private.billing_plans enable row level security;
alter table private.billing_plans force row level security;
alter table private.workspace_invoices enable row level security;
alter table private.workspace_invoices force row level security;
revoke all on private.billing_events,private.billing_plans,private.workspace_invoices from public,anon,authenticated,service_role;

create function public.workspace_billing(p_workspace uuid,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; rev integer; op text; cmd uuid;
  prior private.billing_events%rowtype; plan private.billing_plans%rowtype; quote private.workspace_quotes%rowtype;
  doc private.reporting_documents%rowtype; members integer; entitled boolean; subscription boolean;
  usage_minor numeric; tax_minor numeric; subtotal numeric; request_hash bytea;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=p_workspace
    and user_id=actor and role in ('owner','admin') and status='active' for share;
  if not found or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_statement_writes',true)='on',false)
    and coalesce(current_setting('app.thinkframe_billing_writes',true)='on',false);
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
  select coalesce(max(revision),0) into rev from private.billing_events where workspace_id=p_workspace;
  select count(*) into members from public.workspace_members where workspace_id=p_workspace and status='active';
  select enabled into subscription from private.workspace_statement_subscriptions where workspace_id=p_workspace
    order by revision desc limit 1 for share;
  select * into plan from private.billing_plans where workspace_id=p_workspace order by revision desc limit 1;
  select * into quote from private.workspace_quotes where id=plan.quote_id and workspace_id=p_workspace for share;
  entitled:=coalesce(subscription,false) and quote.id is not null and quote.voided_at is null and quote.seats>=members;
  if p_change is not null then
    if not editable or jsonb_typeof(p_change) is distinct from 'object'
      or p_change->'consent' is distinct from 'true'::jsonb or octet_length(p_change::text)>2048 then
      raise exception 'Owner authorization required' using errcode='42501'; end if;
    op:=p_change->>'action'; cmd:=(p_change->>'id')::uuid;
    request_hash:=sha256(convert_to(p_change::text,'UTF8'));
    select * into prior from private.billing_events where id=cmd;
    if found then
      if (prior.workspace_id,prior.actor,prior.request_hash) is distinct from (p_workspace,actor,request_hash) then
        raise exception 'Command conflict' using errcode='23505'; end if;
      return public.workspace_billing(p_workspace,null);
    end if;
    if (p_change->>'revision')::integer is distinct from rev then
      raise exception 'Refresh billing history' using errcode='23505'; end if;
    rev:=rev+1;
    insert into private.billing_events(workspace_id,revision,id,actor,action,request_hash)
      values(p_workspace,rev,cmd,actor,op,request_hash);
    if op='subscribe' then
      select * into quote from private.workspace_quotes where id=(p_change->>'quote_id')::uuid
        and workspace_id=p_workspace and voided_at is null and seats>=members for share;
      if not found or subscription is distinct from true or length(btrim(p_change->>'tax_label'))<1 then
        raise exception 'Reporting, active seats and current terms required' using errcode='23505'; end if;
      insert into private.billing_plans values(p_workspace,rev,quote.id,btrim(p_change->>'tax_label'),
        (p_change->>'tax_bps')::integer,(p_change->>'rate_minor')::integer);
    elsif op='cancel' and plan.quote_id is not null then
      insert into private.billing_plans(workspace_id,revision) values(p_workspace,rev);
    elsif op='draft' and entitled then
      select * into doc from private.reporting_documents where workspace_id=p_workspace
        and id=(p_change->>'document_id')::uuid and summary->>'cost_status'='zero_verified' for share;
      if not found or coalesce(doc.summary->>'total_tokens','') !~ '^[0-9]{1,20}$' then
        raise exception 'Closed statement required' using errcode='22023'; end if;
      usage_minor:=div((doc.summary->>'total_tokens')::numeric*plan.rate_minor+500000,1000000);
      subtotal:=quote.estimate_minor+usage_minor;
      tax_minor:=div(subtotal*plan.tax_bps+5000,10000);
      insert into private.workspace_invoices(id,workspace_id,plan_revision,document_id,snapshot)
        values(cmd,p_workspace,plan.revision,doc.id,jsonb_build_object(
          'kind','internal_invoice','month',doc.month,'statement',doc.summary,'plan',quote.plan_name,
          'currency',quote.currency,'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,
          'seat_minor',quote.estimate_minor::text,'rate_minor',plan.rate_minor,'usage_minor',usage_minor::text,
          'tax_label',plan.tax_label,'tax_bps',plan.tax_bps,'tax_minor',tax_minor::text,
          'total_minor',(subtotal+tax_minor)::text,'amount_due_minor',0));
    elsif op in ('issue','void') then
      update private.workspace_invoices set state=case when op='issue' then 'issued' else 'void' end,
        issued_at=case when op='issue' then clock_timestamp() else issued_at end,
        voided_at=case when op='void' then clock_timestamp() end
        where workspace_id=p_workspace and id=(p_change->>'invoice_id')::uuid and state<>'void'
        and (op='void' or (entitled and state='draft' and plan_revision=plan.revision));
      if not found then raise exception 'Invoice unavailable' using errcode='23505'; end if;
    else raise exception 'Billing action unavailable' using errcode='23505'; end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'billing.internal.'||op,jsonb_build_object('revision',rev,'command',cmd,
        'invoice_id',case when op='draft' then cmd else (p_change->>'invoice_id')::uuid end));
    return public.workspace_billing(p_workspace,null);
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'revision',rev,
    'can_edit',editable,'reporting',coalesce(subscription,false),'members',members,
    'entitled',entitled,'payments_enabled',false,
    'current_plan',case when quote.id is not null then jsonb_build_object('revision',plan.revision,'quote_id',quote.id,
      'name',quote.plan_name,'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,'currency',quote.currency,
      'tax_bps',plan.tax_bps,'tax_label',plan.tax_label,'rate_minor',plan.rate_minor,'withdrawn',quote.voided_at is not null) end,
    'plans',coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'name',q.plan_name,'seats',q.seats,
      'currency',q.currency,'unit_minor',q.monthly_unit_minor) order by q.issued_at desc)
      from private.workspace_quotes q where q.workspace_id=p_workspace and q.voided_at is null),'[]'::jsonb),
    'periods',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'month',d.month,'tokens',d.summary->>'total_tokens')
      order by d.month desc) from private.reporting_documents d where d.workspace_id=p_workspace
        and not exists(select from private.workspace_invoices i where i.workspace_id=p_workspace
          and i.document_id=d.id and i.state<>'void')),'[]'::jsonb),
    'invoices',coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from
      (select * from private.workspace_invoices where workspace_id=p_workspace order by created_at desc limit 120) t),'[]'::jsonb),
    'history',coalesce((select jsonb_agg(to_jsonb(t) order by t.revision desc) from
      (select id,revision,b.actor,action,created_at from private.billing_events b where workspace_id=p_workspace
       order by revision desc limit 50) t),'[]'::jsonb));
end $$;
revoke all on function public.workspace_billing(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.workspace_billing(uuid,jsonb) to authenticated;
commit;

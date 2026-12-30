-- Owner-reviewed internal allocation records. Extend the existing billing
-- event ledger; do not create payment balances, external receipts or prices.
-- Depends on 20261215001300 and the shared canonical JSON helper from006.
begin;

alter table private.billing_events drop constraint billing_events_action_check;
alter table private.billing_events add constraint billing_events_action_check check(action in (
  'subscribe','cancel','draft','issue','void','adjust','reverse_adjustment',
  'define_entitlements','withdraw_entitlements','subscribe_entitlements','suspend_entitlements',
  'cancel_entitlements','restore_entitlements','renew_entitlements','expire_entitlements',
  'configure_entitlement_renewal'));
alter table private.billing_events add column details jsonb not null default '{}'::jsonb
  check(jsonb_typeof(details)='object' and octet_length(details::text)<=4096);
create index billing_invoice_event_history on private.billing_events(workspace_id,(details->>'invoice_id'),revision)
  where details ? 'invoice_id';
create unique index billing_adjustment_reversal_once on private.billing_events(workspace_id,(details->>'adjustment_id'))
  where action='reverse_adjustment';

create function private.billing_tax_information_valid(p_value jsonb) returns boolean
language plpgsql immutable set search_path='' as $body$
declare key text; value jsonb; supplied integer:=0;
begin
  if p_value is null or p_value='null'::jsonb then return true; end if;
  if jsonb_typeof(p_value) is distinct from 'object' or octet_length(p_value::text)>2048
    or p_value-array['jurisdiction','reference','note']<>'{}'::jsonb then return false; end if;
  for key,value in select * from jsonb_each(p_value) loop
    if value='null'::jsonb then continue; end if;
    if jsonb_typeof(value) is distinct from 'string' or value#>>'{}' is distinct from btrim(value#>>'{}')
      or length(value#>>'{}') not between 1 and case when key='note' then 240 else 80 end
      or value#>>'{}' ~ '[[:cntrl:]]' then return false; end if;
    supplied:=supplied+1;
  end loop;
  return supplied>0;
end
$body$;
revoke all on function private.billing_tax_information_valid(jsonb) from public,anon,authenticated,service_role;

alter table private.billing_plans add column tax_information jsonb,
  add constraint billing_plan_tax_information_check check(tax_information is null or
    (quote_id is not null and entitlement_kind is null and private.billing_tax_information_valid(tax_information)));
alter table private.workspace_invoices
  add column issued_review_digest text check(issued_review_digest ~ '^[0-9a-f]{64}$'),
  add column voided_review_digest text check(voided_review_digest ~ '^[0-9a-f]{64}$');
create index workspace_invoice_history on private.workspace_invoices(workspace_id,created_at desc,id desc);

-- Existing historical records are preserved. The new column is empty on old
-- events; no exact approval digest or missing audit association is invented.
create function private.billing_event_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(old)-'actor') is distinct from (to_jsonb(new)-'actor')
    or old.actor is distinct from new.actor and new.actor is not null then
    raise exception 'Billing events are append only' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_event_immutable before update on private.billing_events
  for each row execute function private.billing_event_immutable();

create function private.billing_plan_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if old is distinct from new then raise exception 'Billing plan revisions are immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_plan_immutable before update on private.billing_plans
  for each row execute function private.billing_plan_immutable();

create function private.billing_document_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(old)-'issued_by') is distinct from (to_jsonb(new)-'issued_by')
    or old.issued_by is distinct from new.issued_by and new.issued_by is not null then
    raise exception 'Closed reporting documents are immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_document_immutable before update on private.reporting_documents
  for each row execute function private.billing_document_immutable();

create function private.billing_quote_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(old)-array['issued_by','voided_by','voided_at'])
      is distinct from (to_jsonb(new)-array['issued_by','voided_by','voided_at'])
    or old.issued_by is distinct from new.issued_by and new.issued_by is not null
    or old.voided_at is not null and old.voided_at is distinct from new.voided_at
    or old.voided_at is not null and old.voided_by is distinct from new.voided_by and new.voided_by is not null
    or old.voided_at is null and new.voided_at is null and old.voided_by is distinct from new.voided_by
    or old.voided_at is null and new.voided_at is not null and
      (new.voided_by is distinct from auth.uid() or new.voided_at<old.issued_at) then
    raise exception 'Quote terms are immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_quote_immutable before update on private.workspace_quotes
  for each row execute function private.billing_quote_immutable();

create function private.billing_invoice_terms_valid(p_terms jsonb) returns boolean
language plpgsql immutable set search_path='' as $body$
declare key text; seats numeric; usage numeric; tax numeric; statement jsonb:=p_terms->'statement';
begin
  if jsonb_typeof(p_terms) is distinct from 'object' or octet_length(p_terms::text)>4096
    or p_terms-array['kind','month','statement','plan','currency','seats','unit_minor','seat_minor',
      'rate_minor','usage_minor','tax_label','tax_bps','tax_minor','total_minor','amount_due_minor',
      'currency_precision','rounding','tax_information']<>'{}'::jsonb
    or not(p_terms ?& array['kind','month','statement','plan','currency','seats','unit_minor','seat_minor',
      'rate_minor','usage_minor','tax_label','tax_bps','tax_minor','total_minor','amount_due_minor'])
    or p_terms->>'kind' is distinct from 'internal_invoice' or p_terms->'amount_due_minor' is distinct from '0'::jsonb
    or coalesce(p_terms->>'currency','') not in ('USD','EUR','GBP','INR')
    or coalesce(p_terms->>'month','') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or jsonb_typeof(statement) is distinct from 'object'
    or statement-array['month','receipts','input_tokens','output_tokens','total_tokens','cost_status']<>'{}'::jsonb
    or statement->>'month' is distinct from p_terms->>'month'
    or statement->>'cost_status' is distinct from 'zero_verified'
    or jsonb_typeof(statement->'receipts') is distinct from 'number'
    or coalesce(statement->>'receipts','') !~ '^[1-9][0-9]{0,18}$'
    or (p_terms ? 'currency_precision')<>(p_terms ? 'rounding')
    or p_terms ? 'currency_precision' and (p_terms->'currency_precision' is distinct from '2'::jsonb
      or p_terms->>'rounding' is distinct from 'half_up_minor_unit')
    or not private.billing_tax_information_valid(p_terms->'tax_information') then return false; end if;
  foreach key in array array['plan','tax_label'] loop
    if jsonb_typeof(p_terms->key) is distinct from 'string'
      or length(btrim(p_terms->>key)) not between 1 and 80 or p_terms->>key ~ '[[:cntrl:]]' then return false; end if;
  end loop;
  foreach key in array array['input_tokens','output_tokens','total_tokens'] loop
    if jsonb_typeof(statement->key) is distinct from 'string'
      or coalesce(statement->>key,'') !~ '^(0|[1-9][0-9]{0,19})$' then return false; end if;
  end loop;
  -- Retain the provider's independently reported total, as in the original
  -- verified-receipt ledger. Do not fabricate a sum of category measurements.
  if (statement->>'total_tokens')::numeric<greatest((statement->>'input_tokens')::numeric,
    (statement->>'output_tokens')::numeric) then return false; end if;
  foreach key in array array['seats','unit_minor','rate_minor','tax_bps'] loop
    if jsonb_typeof(p_terms->key) is distinct from 'number'
      or coalesce(p_terms->>key,'') !~ '^(0|[1-9][0-9]{0,8})$' then return false; end if;
  end loop;
  if (p_terms->>'seats')::integer not between 1 and 100000
    or (p_terms->>'unit_minor')::integer>100000000 or (p_terms->>'rate_minor')::integer>100000000
    or (p_terms->>'tax_bps')::integer>10000 then return false; end if;
  foreach key in array array['seat_minor','usage_minor','tax_minor','total_minor'] loop
    if jsonb_typeof(p_terms->key) is distinct from 'string'
      or coalesce(p_terms->>key,'') !~ '^(0|[1-9][0-9]{0,27})$' then return false; end if;
  end loop;
  seats:=(p_terms->>'seats')::numeric*(p_terms->>'unit_minor')::numeric;
  usage:=div((statement->>'total_tokens')::numeric*(p_terms->>'rate_minor')::numeric+500000,1000000);
  tax:=div((seats+usage)*(p_terms->>'tax_bps')::integer+5000,10000);
  return (p_terms->>'seat_minor')::numeric=seats and (p_terms->>'usage_minor')::numeric=usage
    and (p_terms->>'tax_minor')::numeric=tax and (p_terms->>'total_minor')::numeric=seats+usage+tax;
exception when invalid_text_representation or numeric_value_out_of_range then return false;
end
$body$;
revoke all on function private.billing_invoice_terms_valid(jsonb) from public,anon,authenticated,service_role;

create function private.billing_invoice_record(p_invoice private.workspace_invoices) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare adjustments jsonb; history jsonb; item jsonb; result jsonb; totals jsonb; adjustment_revision integer;
  taxable numeric:=0; non_taxable numeric:=0; base numeric; tax numeric; complete boolean;
begin
  if p_invoice.id is null or not private.billing_invoice_terms_valid(p_invoice.snapshot) then
    raise exception 'Invalid retained invoice terms' using errcode='23505'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'revision',a.revision,'actor',a.actor,
    'amount_minor',a.details->>'amount_minor','tax_treatment',a.details->>'tax_treatment',
    'reason',a.details->>'reason','created_at',a.created_at,'reversal',case when r.id is not null then
      jsonb_build_object('id',r.id,'revision',r.revision,'actor',r.actor,'reason',r.details->>'reason','created_at',r.created_at) end)
    order by a.revision),'[]'::jsonb),coalesce(max(greatest(a.revision,coalesce(r.revision,0))),0)
    into adjustments,adjustment_revision
    from private.billing_events a left join private.billing_events r on r.workspace_id=a.workspace_id
      and r.action='reverse_adjustment' and r.details->>'adjustment_id'=a.id::text
      and r.details->>'invoice_id'=p_invoice.id::text
    where a.workspace_id=p_invoice.workspace_id and a.action='adjust' and a.details->>'invoice_id'=p_invoice.id::text;
  if jsonb_array_length(adjustments)>32 then raise exception 'Unbounded adjustment history' using errcode='23505'; end if;
  for item in select value from jsonb_array_elements(adjustments) loop
    if item->'reversal'<>'null'::jsonb then continue; end if;
    if item->>'tax_treatment'='taxable' then taxable:=taxable+(item->>'amount_minor')::numeric;
    else non_taxable:=non_taxable+(item->>'amount_minor')::numeric; end if;
  end loop;
  base:=(p_invoice.snapshot->>'seat_minor')::numeric+(p_invoice.snapshot->>'usage_minor')::numeric;
  if least(base+taxable,base+taxable+non_taxable)<0 then
    raise exception 'Adjustment makes the subtotal or taxable base negative' using errcode='22023'; end if;
  tax:=div((base+taxable)*(p_invoice.snapshot->>'tax_bps')::integer+5000,10000);
  totals:=jsonb_build_object('seat_minor',p_invoice.snapshot->>'seat_minor','usage_minor',p_invoice.snapshot->>'usage_minor',
    'base_subtotal_minor',base::text,'taxable_adjustment_minor',taxable::text,'non_taxable_adjustment_minor',non_taxable::text,
    'adjustment_minor',(taxable+non_taxable)::text,'subtotal_minor',(base+taxable+non_taxable)::text,
    'taxable_minor',(base+taxable)::text,'tax_minor',tax::text,'total_minor',(base+taxable+non_taxable+tax)::text,'amount_due_minor','0');
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'revision',e.revision,'actor',e.actor,'action',e.action,
    'created_at',e.created_at,'reviewed_digest',e.details->>'expected_digest') order by e.revision),'[]'::jsonb)
    into history from private.billing_events e where e.workspace_id=p_invoice.workspace_id
      and e.action in ('draft','adjust','reverse_adjustment','issue','void')
      and (e.details->>'invoice_id'=p_invoice.id::text or e.id=p_invoice.id and e.action='draft');
  complete:=exists(select from private.billing_events e where e.workspace_id=p_invoice.workspace_id
    and e.id=p_invoice.id and e.action='draft' and e.details->>'invoice_id'=p_invoice.id::text)
    and (p_invoice.issued_at is null or p_invoice.issued_review_digest is not null)
    and (p_invoice.voided_at is null or p_invoice.voided_review_digest is not null);
  result:=to_jsonb(p_invoice)||jsonb_build_object('currency_precision',2,'rounding','half_up_minor_unit',
    'adjustment_revision',adjustment_revision,'adjustment_limit',32,'adjustments',adjustments,'totals',totals,
    'history',history,'history_complete',complete);
  return result||jsonb_build_object('review_digest',private.graph_media_payload_digest(jsonb_build_object(
    'schema','thinkframe.internal-invoice-review.v1','invoice',result-array['history','history_complete'])));
end
$body$;
revoke all on function private.billing_invoice_record(private.workspace_invoices) from public,anon,authenticated,service_role;

create function private.billing_invoice_immutable() returns trigger
language plpgsql security definer set search_path='' as $body$
declare event private.billing_events%rowtype; terms jsonb; plan private.billing_plans%rowtype;
  quote private.workspace_quotes%rowtype; doc private.reporting_documents%rowtype; digest text;
begin
  if not private.billing_invoice_terms_valid(new.snapshot) then
    raise exception 'Invalid internal invoice terms' using errcode='22023'; end if;
  if tg_op='INSERT' then
    select * into event from private.billing_events where workspace_id=new.workspace_id and id=new.id and action='draft';
    select * into plan from private.billing_plans where workspace_id=new.workspace_id and revision=new.plan_revision
      and entitlement_kind is null;
    select * into quote from private.workspace_quotes where id=plan.quote_id and workspace_id=new.workspace_id;
    select * into doc from private.reporting_documents where workspace_id=new.workspace_id and id=new.document_id;
    if event.id is null or event.details->>'invoice_id' is distinct from new.id::text or doc.id is null or quote.id is null
      or new.created_at is distinct from event.created_at
      or new.state<>'draft' or new.issued_at is not null or new.voided_at is not null
      or new.issued_review_digest is not null or new.voided_review_digest is not null
      or new.snapshot->'statement' is distinct from doc.summary or new.snapshot->>'month' is distinct from doc.month
      or new.snapshot->>'plan' is distinct from quote.plan_name or new.snapshot->>'currency' is distinct from quote.currency
      or new.snapshot->'seats' is distinct from to_jsonb(quote.seats)
      or new.snapshot->'unit_minor' is distinct from to_jsonb(quote.monthly_unit_minor)
      or new.snapshot->'rate_minor' is distinct from to_jsonb(plan.rate_minor)
      or new.snapshot->'tax_bps' is distinct from to_jsonb(plan.tax_bps)
      or new.snapshot->>'tax_label' is distinct from plan.tax_label
      or new.snapshot->'tax_information' is distinct from coalesce(plan.tax_information,'null'::jsonb)
      or new.snapshot->'currency_precision' is distinct from '2'::jsonb
      or new.snapshot->>'rounding' is distinct from 'half_up_minor_unit' then
      raise exception 'Invoice source, currency or tax terms changed' using errcode='23505'; end if;
    return new;
  end if;
  if (old.id,old.workspace_id,old.plan_revision,old.document_id,old.snapshot,old.created_at)
    is distinct from (new.id,new.workspace_id,new.plan_revision,new.document_id,new.snapshot,new.created_at)
    or old.state not in ('draft','issued') or new.state not in ('issued','void') or old.state=new.state then
    raise exception 'Invoice snapshots and completed lifecycle transitions are immutable' using errcode='23505'; end if;
  digest:=private.billing_invoice_record(old::private.workspace_invoices)->>'review_digest';
  select * into event from private.billing_events where workspace_id=old.workspace_id
    and action=case when new.state='issued' then 'issue' else 'void' end
    and details->>'invoice_id'=old.id::text and details->>'expected_digest'=digest order by revision desc limit 1;
  if event.id is null or event.actor is distinct from auth.uid() then
    raise exception 'Exact owner invoice review required' using errcode='42501'; end if;
  if new.state='issued' then
    if old.state<>'draft' or new.issued_at is distinct from event.created_at or new.issued_review_digest is distinct from digest
      or new.voided_at is not null or new.voided_review_digest is not null then
      raise exception 'Issue receipt changed' using errcode='23505'; end if;
  elsif (new.issued_at,new.issued_review_digest) is distinct from (old.issued_at,old.issued_review_digest)
    or new.voided_at is distinct from event.created_at or new.voided_review_digest is distinct from digest then
    raise exception 'Void receipt changed' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_invoice_immutable before insert or update on private.workspace_invoices
  for each row execute function private.billing_invoice_immutable();
revoke all on function private.billing_event_immutable(),private.billing_plan_immutable(),
  private.billing_document_immutable(),private.billing_quote_immutable(),private.billing_invoice_immutable()
  from public,anon,authenticated,service_role;

create or replace function public.workspace_billing(p_workspace uuid,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; rev integer; op text; cmd uuid; target uuid;
  prior private.billing_events%rowtype; plan private.billing_plans%rowtype; quote private.workspace_quotes%rowtype;
  doc private.reporting_documents%rowtype; invoice private.workspace_invoices%rowtype; original private.billing_events%rowtype;
  members integer; entitled boolean; subscription boolean; usage_minor numeric; tax_minor numeric; subtotal numeric;
  request_hash bytea; details jsonb; reviewed jsonb; result jsonb; allowed text[]; key text; stamp timestamptz;
  receipt jsonb; adjustment_count integer;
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
  select * into plan from private.billing_plans where workspace_id=p_workspace
    and entitlement_kind is null order by revision desc limit 1;
  select * into quote from private.workspace_quotes where id=plan.quote_id and workspace_id=p_workspace for share;
  entitled:=coalesce(subscription,false) and quote.id is not null and quote.voided_at is null and quote.seats>=members;
  if p_change is not null then
    if not editable or jsonb_typeof(p_change) is distinct from 'object'
      or p_change->'consent' is distinct from 'true'::jsonb or octet_length(p_change::text)>4096 then
      raise exception 'Owner authorization required' using errcode='42501'; end if;
    op:=p_change->>'action';
    allowed:=array['id','revision','consent','action']||case op
      when 'subscribe' then array['quote_id','tax_label','tax_bps','rate_minor','tax_information']
      when 'cancel' then array[]::text[] when 'draft' then array['document_id']
      when 'issue' then array['invoice_id','expected_digest'] when 'void' then array['invoice_id','expected_digest']
      when 'adjust' then array['invoice_id','expected_digest','amount_minor','tax_treatment','reason']
      when 'reverse_adjustment' then array['invoice_id','expected_digest','adjustment_id','reason'] end;
    if coalesce(op,'') not in ('subscribe','cancel','draft','issue','void','adjust','reverse_adjustment')
      or allowed is null or p_change-allowed<>'{}'::jsonb
      or not(p_change ?& array['id','revision','consent','action'])
      or jsonb_typeof(p_change->'id') is distinct from 'string'
      or coalesce(p_change->>'id','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(p_change->'revision') is distinct from 'number'
      or coalesce(p_change->>'revision','') !~ '^(0|[1-9][0-9]{0,9})$'
      or (p_change->>'revision')::numeric>2147483646 then
      raise exception 'Invalid billing command' using errcode='22023'; end if;
    cmd:=(p_change->>'id')::uuid;
    if op='subscribe' then
      if not(p_change ?& array['quote_id','tax_label','tax_bps','rate_minor'])
        or jsonb_typeof(p_change->'tax_label') is distinct from 'string'
        or p_change->>'tax_label' is distinct from btrim(p_change->>'tax_label')
        or length(p_change->>'tax_label') not between 1 and 80 or p_change->>'tax_label' ~ '[[:cntrl:]]'
        or not private.billing_tax_information_valid(p_change->'tax_information') then
        raise exception 'Exact owner tax information required' using errcode='22023'; end if;
      foreach key in array array['tax_bps','rate_minor'] loop
        if jsonb_typeof(p_change->key) is distinct from 'number'
          or coalesce(p_change->>key,'') !~ '^(0|[1-9][0-9]{0,8})$' then
          raise exception 'Integer tax and rate terms required' using errcode='22023'; end if;
      end loop;
      if (p_change->>'tax_bps')::integer>10000 or (p_change->>'rate_minor')::integer>100000000 then
        raise exception 'Internal terms exceed their ceilings' using errcode='22023'; end if;
      target:=(p_change->>'quote_id')::uuid;
    elsif op='draft' then target:=(p_change->>'document_id')::uuid;
    elsif op in ('issue','void','adjust','reverse_adjustment') then
      if jsonb_typeof(p_change->'expected_digest') is distinct from 'string'
        or coalesce(p_change->>'expected_digest','') !~ '^[0-9a-f]{64}$' then
        raise exception 'Exact invoice review required' using errcode='22023'; end if;
      target:=(p_change->>'invoice_id')::uuid;
      if op in ('adjust','reverse_adjustment') and (jsonb_typeof(p_change->'reason') is distinct from 'string'
        or p_change->>'reason' is distinct from btrim(p_change->>'reason')
        or length(p_change->>'reason') not between 1 and 240 or p_change->>'reason' ~ '[[:cntrl:]]') then
        raise exception 'Explicit adjustment reason required' using errcode='22023'; end if;
      if op='adjust' and (jsonb_typeof(p_change->'amount_minor') is distinct from 'string'
        or coalesce(p_change->>'amount_minor','') !~ '^-?[1-9][0-9]{0,13}$'
        or abs((p_change->>'amount_minor')::numeric)>10000000000000
        or coalesce(p_change->>'tax_treatment','') not in ('taxable','non_taxable')) then
        raise exception 'Bounded signed minor units and tax treatment required' using errcode='22023'; end if;
      if op='reverse_adjustment' then perform (p_change->>'adjustment_id')::uuid; end if;
    end if;
    if op<>'cancel' and target is null then raise exception 'Billing subject required' using errcode='22023'; end if;
    request_hash:=sha256(convert_to(p_change::text,'UTF8'));
    select * into prior from private.billing_events where id=cmd;
    if found then
      if (prior.workspace_id,prior.actor,prior.request_hash,prior.action) is distinct from (p_workspace,actor,request_hash,op)
        or prior.action not in ('subscribe','cancel','draft','issue','void','adjust','reverse_adjustment') then
        raise exception 'Command conflict' using errcode='23505'; end if;
      result:=public.workspace_billing(p_workspace,null);
      -- Historical draft commands already use their invoice identity. Recover
      -- that proven association without inventing an exact approval digest.
      target:=case when prior.action='draft' then prior.id else (prior.details->>'invoice_id')::uuid end;
      if target is not null then
        select * into invoice from private.workspace_invoices where workspace_id=p_workspace and id=target;
        if found then result:=result||jsonb_build_object('selected_invoice',private.billing_invoice_record(invoice)); end if;
      end if;
      return result||jsonb_build_object('command_receipt',jsonb_build_object('id',prior.id,'revision',prior.revision,
        'action',prior.action,'actor',prior.actor,'created_at',prior.created_at,'invoice_id',target,
        'reviewed_digest',prior.details->>'expected_digest','request_digest',encode(prior.request_hash,'hex'),'reused',true));
    end if;
    if (p_change->>'revision')::integer<>rev or rev>=2147483647 then
      raise exception 'Refresh billing history' using errcode='23505'; end if;
    details:='{}'::jsonb;
    if op in ('issue','void','adjust','reverse_adjustment') then
      select * into invoice from private.workspace_invoices where workspace_id=p_workspace and id=target for update;
      if not found then raise exception 'Invoice unavailable' using errcode='23505'; end if;
      reviewed:=private.billing_invoice_record(invoice);
      if reviewed->>'review_digest' is distinct from p_change->>'expected_digest' then
        raise exception 'Invoice content changed; review the current record' using errcode='23505'; end if;
      if invoice.state='void' or op in ('adjust','reverse_adjustment','issue') and invoice.state<>'draft'
        or op='issue' and (not entitled or invoice.plan_revision<>plan.revision) then
        raise exception 'Invoice lifecycle action unavailable' using errcode='23505'; end if;
      details:=jsonb_build_object('invoice_id',target,'expected_digest',p_change->>'expected_digest');
      if op='adjust' then
        if jsonb_array_length(reviewed->'adjustments')>=32 then
          raise exception 'Adjustment limit reached; retained adjustments may still be reversed' using errcode='54000'; end if;
        details:=details||jsonb_build_object('amount_minor',p_change->>'amount_minor','tax_treatment',p_change->>'tax_treatment',
          'reason',p_change->>'reason','currency',invoice.snapshot->>'currency','currency_precision',2);
      elsif op='reverse_adjustment' then
        select * into original from private.billing_events e where e.workspace_id=p_workspace
          and e.id=(p_change->>'adjustment_id')::uuid and e.action='adjust' and e.details->>'invoice_id'=target::text;
        if not found or exists(select from private.billing_events e where e.workspace_id=p_workspace
          and e.action='reverse_adjustment' and e.details->>'adjustment_id'=original.id::text) then
          raise exception 'Retained unreversed adjustment required' using errcode='23505'; end if;
        details:=details||jsonb_build_object('adjustment_id',original.id,'reason',p_change->>'reason');
      end if;
    elsif op='subscribe' then
      select * into quote from private.workspace_quotes where id=target and workspace_id=p_workspace
        and voided_at is null and seats>=members for share;
      if not found or subscription is distinct from true then
        raise exception 'Reporting, active seats and current terms required' using errcode='23505'; end if;
      details:=jsonb_build_object('quote_id',quote.id,'currency',quote.currency,'currency_precision',2);
    elsif op='cancel' then
      if plan.quote_id is null then raise exception 'Internal plan unavailable' using errcode='23505'; end if;
      details:=jsonb_build_object('plan_revision',plan.revision);
    elsif op='draft' then
      if not entitled then raise exception 'Internal invoicing unavailable' using errcode='23505'; end if;
      select * into doc from private.reporting_documents where workspace_id=p_workspace and id=target
        and summary->>'cost_status'='zero_verified' for share;
      if not found or coalesce(doc.summary->>'total_tokens','') !~ '^(0|[1-9][0-9]{0,19})$' then
        raise exception 'Closed statement required' using errcode='22023'; end if;
      details:=jsonb_build_object('invoice_id',cmd,'document_id',doc.id,'plan_revision',plan.revision);
    end if;
    rev:=rev+1; stamp:=clock_timestamp();
    insert into private.billing_events(workspace_id,revision,id,actor,action,request_hash,created_at,details)
      values(p_workspace,rev,cmd,actor,op,request_hash,stamp,details);
    if op='subscribe' then
      insert into private.billing_plans(workspace_id,revision,quote_id,tax_label,tax_bps,rate_minor,tax_information)
        values(p_workspace,rev,quote.id,p_change->>'tax_label',(p_change->>'tax_bps')::integer,
          (p_change->>'rate_minor')::integer,nullif(p_change->'tax_information','null'::jsonb));
    elsif op='cancel' then
      insert into private.billing_plans(workspace_id,revision) values(p_workspace,rev);
    elsif op='draft' then
      usage_minor:=div((doc.summary->>'total_tokens')::numeric*plan.rate_minor+500000,1000000);
      subtotal:=quote.estimate_minor+usage_minor; tax_minor:=div(subtotal*plan.tax_bps+5000,10000);
      insert into private.workspace_invoices(id,workspace_id,plan_revision,document_id,created_at,snapshot)
        values(cmd,p_workspace,plan.revision,doc.id,stamp,jsonb_build_object(
          'kind','internal_invoice','month',doc.month,'statement',doc.summary,'plan',quote.plan_name,
          'currency',quote.currency,'currency_precision',2,'rounding','half_up_minor_unit',
          'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,'seat_minor',quote.estimate_minor::text,
          'rate_minor',plan.rate_minor,'usage_minor',usage_minor::text,'tax_label',plan.tax_label,
          'tax_bps',plan.tax_bps,'tax_information',plan.tax_information,'tax_minor',tax_minor::text,
          'total_minor',(subtotal+tax_minor)::text,'amount_due_minor',0));
      target:=cmd;
    elsif op='issue' then
      update private.workspace_invoices set state='issued',issued_at=stamp,issued_review_digest=p_change->>'expected_digest'
        where id=target and workspace_id=p_workspace;
    elsif op='void' then
      update private.workspace_invoices set state='void',voided_at=stamp,voided_review_digest=p_change->>'expected_digest'
        where id=target and workspace_id=p_workspace;
    elsif op in ('adjust','reverse_adjustment') then
      -- Derive all effective totals from append-only events inside this same
      -- transaction; invalid negative bases roll the new event back atomically.
      perform private.billing_invoice_record(invoice);
    end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'billing.internal.'||op,jsonb_build_object('revision',rev,'command',cmd,
        'invoice_id',details->>'invoice_id','reviewed_digest',details->>'expected_digest'));
    result:=public.workspace_billing(p_workspace,null);
    if details ? 'invoice_id' then
      select * into invoice from private.workspace_invoices where workspace_id=p_workspace and id=(details->>'invoice_id')::uuid;
      result:=result||jsonb_build_object('selected_invoice',private.billing_invoice_record(invoice));
    end if;
    return result||jsonb_build_object('command_receipt',jsonb_build_object('id',cmd,'revision',rev,'action',op,
      'actor',actor,'created_at',stamp,'invoice_id',details->>'invoice_id','reviewed_digest',details->>'expected_digest',
      'request_digest',encode(request_hash,'hex'),'reused',false));
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'revision',rev,
    'can_edit',editable,'reporting',coalesce(subscription,false),'members',members,'entitled',entitled,'payments_enabled',false,
    'currency_precision',jsonb_build_object('USD',2,'EUR',2,'GBP',2,'INR',2),'rounding','half_up_minor_unit',
    'adjustment_limit',32,'max_adjustment_minor','10000000000000','invoice_limit',10,'history_limit',50,
    'invoice_count',(select count(*) from private.workspace_invoices where workspace_id=p_workspace),
    'history_count',(select count(*) from private.billing_events where workspace_id=p_workspace),
    'history_complete',(select count(*)<=50 from private.billing_events where workspace_id=p_workspace),
    'next_history_revision',case when (select count(*)>50 from private.billing_events where workspace_id=p_workspace) then
      (select revision from private.billing_events where workspace_id=p_workspace order by revision desc offset 49 limit 1) end,
    'next_invoice_id',case when (select count(*)>10 from private.workspace_invoices where workspace_id=p_workspace) then
      (select id from private.workspace_invoices where workspace_id=p_workspace order by created_at desc,id desc offset 9 limit 1) end,
    'command_receipt',null,'selected_invoice',null,
    'current_plan',case when quote.id is not null then jsonb_build_object('revision',plan.revision,'quote_id',quote.id,
      'name',quote.plan_name,'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,'currency',quote.currency,'currency_precision',2,
      'tax_bps',plan.tax_bps,'tax_label',plan.tax_label,'tax_information',plan.tax_information,
      'rate_minor',plan.rate_minor,'withdrawn',quote.voided_at is not null) end,
    'plans',coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'name',q.plan_name,'seats',q.seats,
      'currency',q.currency,'currency_precision',2,'unit_minor',q.monthly_unit_minor) order by q.issued_at desc)
      from private.workspace_quotes q where q.workspace_id=p_workspace and q.voided_at is null),'[]'::jsonb),
    'periods',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'month',d.month,'tokens',d.summary->>'total_tokens') order by d.month desc)
      from (select r.* from private.reporting_documents r where r.workspace_id=p_workspace and not exists(
        select from private.workspace_invoices i where i.workspace_id=p_workspace and i.document_id=r.id and i.state<>'void')
        order by r.month desc limit 120) d),'[]'::jsonb),
    'invoices',coalesce((select jsonb_agg(private.billing_invoice_record(t.invoice) order by (t.invoice).created_at desc,(t.invoice).id desc)
      from (select i as invoice from private.workspace_invoices i where i.workspace_id=p_workspace
        order by i.created_at desc,i.id desc limit 10) t),'[]'::jsonb),
    'history',coalesce((select jsonb_agg(to_jsonb(t) order by t.revision desc) from
      (select id,revision,b.actor,action,created_at,b.details from private.billing_events b where workspace_id=p_workspace
       order by revision desc limit 50) t),'[]'::jsonb));
end
$body$;
revoke all on function public.workspace_billing(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.workspace_billing(uuid,jsonb) to authenticated;

create function public.read_workspace_invoice(p_workspace uuid,p_invoice uuid,p_before uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare report jsonb; invoice private.workspace_invoices%rowtype; remaining bigint; rows jsonb; next_id uuid;
begin
  -- The existing administrative read repeats current membership, restrictions
  -- and its workspace revision lock in this same transaction.
  report:=public.workspace_billing(p_workspace,null);
  if (p_invoice is null)=(p_before is null) then
    raise exception 'Select one retained invoice or one history cursor' using errcode='22023'; end if;
  select * into invoice from private.workspace_invoices where workspace_id=p_workspace and id=coalesce(p_invoice,p_before);
  if not found then raise exception 'Invoice unavailable' using errcode='42501'; end if;
  if p_invoice is not null then
    return report||jsonb_build_object('selected_invoice',private.billing_invoice_record(invoice)); end if;
  select count(*) into remaining from private.workspace_invoices i where i.workspace_id=p_workspace
    and (i.created_at,i.id)<(invoice.created_at,invoice.id);
  select coalesce(jsonb_agg(private.billing_invoice_record(t.entry) order by (t.entry).created_at desc,(t.entry).id desc),'[]'::jsonb)
    into rows from (select i as entry from private.workspace_invoices i where i.workspace_id=p_workspace
      and (i.created_at,i.id)<(invoice.created_at,invoice.id) order by i.created_at desc,i.id desc limit 10) t;
  if remaining>10 then next_id:=(rows->9->>'id')::uuid; end if;
  return report||jsonb_build_object('invoices',rows,'next_invoice_id',next_id);
end
$body$;
revoke all on function public.read_workspace_invoice(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_workspace_invoice(uuid,uuid,uuid) to authenticated;

create function public.read_workspace_billing_history(p_workspace uuid,p_before_revision integer) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare report jsonb; history jsonb; remaining bigint; next_revision integer;
begin
  if p_before_revision is null or p_before_revision<1 then
    raise exception 'A retained administrative-history cursor is required' using errcode='22023'; end if;
  report:=public.workspace_billing(p_workspace,null);
  select count(*) into remaining from private.billing_events e where e.workspace_id=p_workspace and e.revision<p_before_revision;
  select coalesce(jsonb_agg(to_jsonb(t) order by t.revision desc),'[]'::jsonb) into history from (
    select e.id,e.revision,e.actor,e.action,e.created_at,e.details from private.billing_events e
      where e.workspace_id=p_workspace and e.revision<p_before_revision order by e.revision desc limit 50) t;
  if remaining>50 then next_revision:=(history->49->>'revision')::integer; end if;
  return report||jsonb_build_object('history',history,'next_history_revision',next_revision,
    'history_complete',jsonb_array_length(history)=(report->>'history_count')::bigint);
end
$body$;
revoke all on function public.read_workspace_billing_history(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_workspace_billing_history(uuid,integer) to authenticated;

commit;

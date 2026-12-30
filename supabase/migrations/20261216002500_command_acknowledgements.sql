-- Read-only resolution, including commands outside the current history page.
create function public.billing_command_ack(p_workspace uuid,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; prior private.billing_events%rowtype; invoice private.workspace_invoices%rowtype; target uuid;
begin
 report:=public.workspace_billing(p_workspace,null);
 select * into prior from private.billing_events where workspace_id=p_workspace and actor=auth.uid()
   and id=(p_change->>'id')::uuid and action=p_change->>'action'
   and action in ('subscribe','cancel','draft','issue','void','adjust','reverse_adjustment')
   and request_hash=sha256(convert_to(p_change::text,'UTF8'));
 if not found then raise exception 'Command not confirmed' using errcode='40001'; end if;
 target:=case when prior.action='draft' then prior.id else (prior.details->>'invoice_id')::uuid end;
 if target is not null then
   select * into strict invoice from private.workspace_invoices where workspace_id=p_workspace and id=target;
   report:=report||jsonb_build_object('selected_invoice',private.billing_invoice_record(invoice));
 end if;
 return report||jsonb_build_object('command_receipt',jsonb_build_object('id',prior.id,'revision',prior.revision,
   'action',prior.action,'actor',prior.actor,'created_at',prior.created_at,'invoice_id',target,
   'reviewed_digest',prior.details->>'expected_digest','request_digest',encode(prior.request_hash,'hex'),'reused',true));
end $$;

create function public.template_governance_ack(p_workspace uuid,p_kind text,p_action text,p_query text,
 p_offset integer,p_publisher uuid,p_source uuid,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; item private.template_events%rowtype;
begin
 report:=public.template_governance(p_workspace,p_kind,p_action,p_query,p_offset,p_publisher,p_source,null);
 if p_change->>'publisher' is distinct from auth.uid()::text and report->>'can_admin' is distinct from 'true' then
   raise exception 'Governance unavailable' using errcode='42501';
 end if;
 select * into item from private.template_events where id=(p_change->>'id')::uuid
   and workspace_id=p_workspace and actor_id=auth.uid() and kind=p_kind and event_class<>'installation'
   and command_digest=sha256(convert_to(p_change::text,'UTF8'));
 if not found then raise exception 'Listing change not confirmed' using errcode='40001'; end if;
 return report||jsonb_build_object('command_id',item.id,'reused',true,
   'receipt',private.template_listing_receipt(item)||jsonb_build_object('publisher',p_change->>'publisher'));
end $$;
revoke all on function public.billing_command_ack(uuid,jsonb),
 public.template_governance_ack(uuid,text,text,text,integer,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.billing_command_ack(uuid,jsonb),
 public.template_governance_ack(uuid,text,text,text,integer,uuid,uuid,jsonb) to authenticated;

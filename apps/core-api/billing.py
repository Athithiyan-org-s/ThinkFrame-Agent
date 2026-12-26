"""Workspace-owned internal invoicing. No external collection transport."""
import asyncio
import json
import os
from typing import Protocol
from uuid import UUID

import httpx
from fastapi import HTTPException, Response

from billing_contracts import (
    Adjust, BillingReport, Cancel, Change, Command, Draft, InvoiceChange,
    Review, ReverseAdjustment, Strict, Subscribe, export_invoice, read_invoice,
)

from offline_api import Bearer, rpc
from workspaces import require_workspace_admin
from workspace_entitlements import install_entitlements


class PaymentAdapter(Protocol):
    """No implementation may assume settlement from invoice issuance."""
    def authorize(self,workspace:UUID,invoice:UUID,currency:str,amount_minor:int,idempotency_id:UUID) -> None: ...


class PaymentsDisabled:
    def authorize(self,workspace,invoice,currency,amount_minor,idempotency_id):
        raise PermissionError("External payment processing disabled")


processor:PaymentAdapter=PaymentsDisabled()


def invoice_totals(terms):
    usage=(int(terms["statement"]["total_tokens"])*terms["rate_minor"]+500000)//1000000
    seats=terms["unit_minor"]*terms["seats"]
    tax=((seats+usage)*terms["tax_bps"]+5000)//10000
    return dict(usage_minor=str(usage),seat_minor=str(seats),tax_minor=str(tax),total_minor=str(seats+usage+tax))


def present(report,workspace,actor,writes,body:Command|None=None):
    if (report.get("workspace_id")!=workspace or report.get("actor_id")!=str(actor)
            or report.get("payments_enabled") is not False):
        raise ValueError()
    parsed=BillingReport.model_validate(report)
    for row in report["invoices"]:
        read_invoice(row,workspace)
    if report["selected_invoice"] is not None:
        read_invoice(report["selected_invoice"],workspace)
    if body is not None:
        if body.change is None and parsed.command_receipt is not None:
            raise ValueError("Unexpected billing mutation receipt")
        if body.change is not None:
            receipt=parsed.command_receipt
            expected_invoice=(body.change.id if isinstance(body.change,Draft)
                              else body.change.invoice_id if isinstance(body.change,InvoiceChange) else None)
            if (receipt is None or receipt.id!=body.change.id or receipt.action!=body.change.action
                    or receipt.revision!=body.change.revision+1 or receipt.invoice_id!=expected_invoice
                    or receipt.reviewed_digest!=(body.change.expected_digest if isinstance(body.change,InvoiceChange) else None)):
                raise ValueError("Exact billing command was not confirmed")
        if body.invoice_id is not None and (parsed.selected_invoice is None or parsed.selected_invoice.id!=body.invoice_id):
            raise ValueError("Selected invoice identity changed")
        if body.before_history_revision is not None and any(row.revision>=body.before_history_revision for row in parsed.history):
            raise ValueError("Administrative history cursor changed")
    editable=parsed.can_edit and writes
    report["can_edit"]=editable
    actions=[]
    def offer(label,operation,**fields):
        if editable:
            actions.append({"label":label,"change":{"action":operation,**fields}})
    current=report["current_plan"]
    if current:
        offer("Cancel internal plan and revoke invoicing","cancel")
    if report["reporting"]:
        for plan in report["plans"]:
            if plan["seats"]>=report["members"]:
                offer(f'Use {plan["name"]} · {plan["seats"]} seats × {plan["unit_minor"]} {plan["currency"]} minor units',
                      "subscribe",quote_id=plan["id"])
    if report["entitled"]:
        for period in report["periods"]:
            offer(f'Draft {period["month"]} · {period["tokens"]} verified tokens',"draft",document_id=period["id"])
    invoices=list(report["invoices"])
    selected=report["selected_invoice"]
    if selected is not None and not any(row["id"]==selected["id"] for row in invoices):
        invoices.append(selected)
    for row in invoices:
        terms=row["snapshot"]
        title=f'{terms["month"]} · {row["totals"]["total_minor"]} {terms["currency"]} minor units · {row["id"]}'
        fixed=dict(invoice_id=row["id"],expected_digest=row["review_digest"])
        if row["state"]=="draft" and report["entitled"] and current["revision"]==row["plan_revision"]:
            offer("Issue internal invoice "+title,"issue",**fixed)
        if row["state"]=="draft" and len(row["adjustments"])<32:
            offer("Adjust draft "+title,"adjust",**fixed)
        if row["state"] in ("issued","draft"):
            offer("Void "+title,"void",**fixed)
        if row["state"]=="draft" and selected is not None and row["id"]==selected["id"]:
            for item in row["adjustments"]:
                if item["reversal"] is None:
                    offer(f'Reverse {item["amount_minor"]} {terms["currency"]} minor-unit adjustment · {item["id"]}',
                          "reverse_adjustment",adjustment_id=item["id"],**fixed)
    report["actions"]=actions
    report["export"]=(export_invoice(selected,workspace).model_dump(mode="json")
                      if body is not None and body.export=="json" else None)
    BillingReport.model_validate(report)
    if len(json.dumps(report,ensure_ascii=False,separators=(",",":")).encode("utf-8"))>2*1024*1024:
        raise ValueError("Billing page exceeds the retained transport bound")
    return report


def install_billing(app,credentials,authenticated_user,client):
    install_entitlements(app,credentials,authenticated_user,client)

    @app.post("/v1/billing")
    async def billing(body:Command,authorization:Bearer,response:Response):
        response.headers["Cache-Control"]="private, no-store"
        if os.getenv("PYTHON_USAGE_READS_ENABLED")!="true":
            raise HTTPException(404,"Billing unavailable")
        writes=all(os.getenv(k)=="true" for k in ("THINKFRAME_STATEMENT_WRITES","THINKFRAME_BILLING_WRITES"))
        if body.change and not writes:
            raise HTTPException(403,"Read only")
        origin,headers=credentials(authorization)
        try:
            async with asyncio.timeout(10),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                await require_workspace_admin(upstream,headers,body.workspace_id,actor)
                workspace=str(body.workspace_id)
                if body.before_history_revision is not None:
                    result=await rpc(upstream,headers,"read_workspace_billing_history",{
                        "p_workspace":workspace,"p_before_revision":body.before_history_revision},dict)
                elif body.invoice_id is not None or body.before_invoice_id is not None:
                    result=await rpc(upstream,headers,"read_workspace_invoice",{
                        "p_workspace":workspace,"p_invoice":str(body.invoice_id) if body.invoice_id else None,
                        "p_before":str(body.before_invoice_id) if body.before_invoice_id else None},dict)
                else:
                    params={"p_workspace":workspace,"p_change":body.change.model_dump(
                        mode="json",exclude_none=True) if body.change else None}
                    try:
                        result=await rpc(upstream,headers,"workspace_billing",params,dict)
                        return present(result,workspace,actor,writes,body)
                    except (HTTPException,KeyError,TypeError,ValueError) as error:
                        if body.change is None or isinstance(error,HTTPException) and error.status_code not in (502,503,504):
                            raise
                        result=await rpc(upstream,headers,"billing_command_ack",params,dict)
                        if (result.get("command_receipt") or {}).get("reused") is not True:
                            raise ValueError("Unconfirmed internal command")
                return present(result,workspace,actor,writes,body)
        except (TimeoutError,httpx.HTTPError,KeyError,TypeError,ValueError):
            raise HTTPException(503,"Billing unavailable. Read history before submitting a new change.") from None

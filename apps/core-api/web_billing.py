"""Private, CSRF-protected invoice review and append-only administration forms."""
import base64
import json
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from fastapi.responses import Response
from pydantic import ValidationError

from billing_contracts import BillingReport, Command, Draft, InvoiceChange, read_invoice
from web_ai import bad_core, confirm, e, exact, input_box, invalid, link, rows, select


def install_billing_forms(app, *, invoke, access, ui, action, hidden, read_form, redirect):
    def path(workspace):
        return f"/app/workspaces/{workspace}/billing"

    def checked(value, command, actor):
        try:
            body = Command.model_validate(command)
            result = BillingReport.model_validate(value)
            if (result.workspace_id, result.actor_id) != (body.workspace_id, actor):
                raise ValueError()
            for item in value["invoices"]:
                read_invoice(item, body.workspace_id)
            if value["selected_invoice"] is not None:
                read_invoice(value["selected_invoice"], body.workspace_id)
            if body.invoice_id is not None and (result.selected_invoice is None or result.selected_invoice.id != body.invoice_id):
                raise ValueError()
            if body.before_history_revision is not None and any(item.revision >= body.before_history_revision for item in result.history):
                raise ValueError()
            receipt, change = result.command_receipt, body.change
            if change is None and receipt is not None:
                raise ValueError()
            if change is not None:
                target = change.id if isinstance(change, Draft) else change.invoice_id if isinstance(change, InvoiceChange) else None
                if (receipt is None or receipt.id != change.id or receipt.action != change.action
                        or receipt.actor != actor or receipt.revision <= change.revision
                        or receipt.invoice_id != target
                        or receipt.reviewed_digest != (change.expected_digest if isinstance(change, InvoiceChange) else None)
                        or target is not None and (result.selected_invoice is None or result.selected_invoice.id != target)):
                    raise ValueError()
            if (body.export is None) != (result.export is None):
                raise ValueError()
            if result.export is not None:
                artifact = json.loads(base64.b64decode(result.export.data, validate=True))
                if artifact != {"schema": "thinkframe.internal-invoice-export.v1", "payments_enabled": False,
                                "amount_due_minor": "0", "invoice": value["selected_invoice"]}:
                    raise ValueError()
            return result, value
        except (ValidationError, TypeError, ValueError, KeyError):
            bad_core()

    async def call(session, workspace, **fields):
        body = {"workspace_id": str(workspace), **fields}
        return checked(await invoke(session, "POST", "/v1/billing", body), body, session.user_id)

    def minor(value):
        value = str(value)
        negative = value.startswith("-")
        digits = (value[1:] if negative else value).zfill(3)
        return ("-" if negative else "") + digits[:-2] + "." + digits[-2:]

    def invoice_view(invoice):
        terms, totals = invoice["snapshot"], invoice["totals"]
        content = ("<h3>" + e(terms["month"]) + " · " + e(invoice["state"]) + "</h3>"
            "<p>" + e(invoice["id"]) + " · " + e(minor(totals["total_minor"])) + " " + e(terms["currency"])
            + " internal allocation · Amount due 0</p><dl>"
            "<dt>Base allocation</dt><dd>" + e(minor(totals["base_subtotal_minor"])) + "</dd>"
            "<dt>Active adjustments</dt><dd>" + e(minor(totals["adjustment_minor"])) + "</dd>"
            "<dt>" + e(terms["tax_label"]) + "</dt><dd>" + e(minor(totals["tax_minor"])) + " · " + e(terms["tax_bps"])
            + " basis points</dd><dt>Precision</dt><dd>Two decimal places; half-up rounding to the minor unit</dd>"
            "<dt>Exact review digest</dt><dd>" + e(invoice["review_digest"]) + "</dd></dl>")
        if terms.get("tax_information"):
            content += "<p>Owner-supplied tax information: " + e(" · ".join(value for value in terms["tax_information"].values() if value)) + "</p>"
        content += "<h4>Adjustments</h4>"
        if not invoice["adjustments"]:
            content += "<p>No adjustments.</p>"
        for adjustment in invoice["adjustments"]:
            content += ("<p>" + e(minor(adjustment["amount_minor"])) + " " + e(terms["currency"]) + " · "
                + e(adjustment["tax_treatment"].replace("_", " ")) + " · " + e(adjustment["reason"]) + "<br>"
                + e(adjustment["created_at"]) + " · Revision " + e(adjustment["revision"]) + " · " + e(adjustment["id"]) + "</p>")
            if adjustment["reversal"]:
                reverse = adjustment["reversal"]
                content += "<p>Reversed at revision " + e(reverse["revision"]) + ": " + e(reverse["reason"]) + " · " + e(reverse["created_at"]) + "</p>"
        return (content + "<details><summary>Immutable terms and invoice audit</summary><p>"
            + ("Complete retained invoice history" if invoice["history_complete"] else "Some historical invoice events are unavailable")
            + "</p><pre>" + e(json.dumps(invoice, indent=2)) + "</pre></details>")

    def render(request, row, view, notice=""):
        workspace, actor = view["workspace_id"], view["actor_id"]
        root = path(workspace)
        content = ("<p>Internal allocations use workspace-supplied terms. No payment is due. Use approved seat estimates and closed statements.</p>"
            + link(root + "/entitlements", "Workspace entitlements and subscription lifecycle") + link(root, "Refresh billing")
            + ("<p role=\"status\">" + e(notice) + "</p>" if notice else "")
            + "<p>Revision " + e(view["revision"]) + " · " + e(view["members"]) + " active members · Invoicing "
            + ("enabled" if view["entitled"] else "inactive") + " · " + ("Owner decisions available" if view["can_edit"] else "Read only") + "</p>")
        content += "<details><summary>Current internal plan</summary><pre>" + e(json.dumps(view["current_plan"], indent=2)) + "</pre></details>"
        content += "<h2>Invoices</h2><p>Showing " + e(len(view["invoices"])) + " of " + e(view["invoice_count"]) + " retained invoices.</p>"
        content += ('<form method="get" action="' + root + '"><label>Read an older invoice by its ID'
            '<input name="invoice_id" maxlength="36" pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}" required>'
            '</label><button>Read exact invoice</button></form>')
        for invoice in rows(view["invoices"], 10):
            content += ("<details><summary>" + e(invoice["snapshot"]["month"]) + " · " + e(invoice["state"]) + " · "
                + e(minor(invoice["totals"]["total_minor"])) + " " + e(invoice["snapshot"]["currency"]) + "</summary>"
                + invoice_view(invoice) + link(root + "?invoice_id=" + invoice["id"], "Select invoice and available decisions")
                + link(root + "/invoices/" + invoice["id"] + "/export", "Export private invoice JSON") + "</details>")
        if view["next_invoice_id"]:
            content += link(root + "?before_invoice_id=" + view["next_invoice_id"], "Older invoices")
        if view["selected_invoice"]:
            invoice = view["selected_invoice"]
            content += ("<section><h2>Selected invoice</h2>" + invoice_view(invoice)
                + link(root + "/invoices/" + invoice["id"] + "/export", "Export private invoice JSON") + "</section>")
        if view["can_edit"]:
            for offer in rows(view["actions"], 1024):
                change = offer["change"]
                fields = (hidden("action", json.dumps(change, separators=(",", ":"))) + hidden("revision", str(view["revision"]))
                    + hidden("id", str(uuid4())) + hidden("actor", actor))
                if change["action"] == "subscribe":
                    fields += input_box("Internal tax label", "tax_label", limit=80)
                    fields += input_box("Tax basis points", "tax_bps", kind="number", min_value=0, max_value=10000)
                    fields += input_box("Minor units per million verified tokens", "rate_minor", kind="number", min_value=0, max_value=100000000)
                    for name, label, length in (("jurisdiction", "Owner-supplied jurisdiction, optional", 80),
                                                ("reference", "Owner-supplied tax reference, optional", 80),
                                                ("note", "Owner-supplied tax note, optional", 240)):
                        fields += f'<label>{e(label)}<input name="{name}" maxlength="{length}"></label>'
                if change["action"] == "adjust":
                    fields += ('<label>Signed adjustment in integer minor units<input name="amount_minor" pattern="-?[1-9][0-9]{0,13}" maxlength="15" required></label>'
                        '<p>100 minor units equals 1.00. A negative amount reduces the allocation. Maximum absolute value '
                        + e(view["max_adjustment_minor"]) + " minor units.</p>")
                    fields += select("Tax treatment", "tax_treatment", (("", "Choose treatment"), ("taxable", "Taxable"), ("non_taxable", "Non-taxable")))
                if change["action"] in ("adjust", "reverse_adjustment"):
                    fields += input_box("Reason", "reason", limit=240)
                if "expected_digest" in change:
                    fields += "<p>Exact reviewed invoice: " + e(change["expected_digest"]) + "</p>"
                content += ("<details><summary>" + e(offer["label"]) + "</summary>"
                    + action(request, root, fields + confirm("I confirm this exact internal decision and the entered terms."), "Record internal decision") + "</details>")
        content += ("<h2>Administrative history</h2><p>Showing " + e(len(view["history"])) + " of " + e(view["history_count"])
            + " events. " + ("Complete retained history." if view["history_complete"] else "One page of retained history; select an invoice for its own audit.")
            + "</p><pre>" + e(json.dumps(view["history"], indent=2)) + "</pre>")
        if view["next_history_revision"] is not None:
            content += link(root + "?before_history_revision=" + str(view["next_history_revision"]), "Older administrative events")
        return ui(request, "Internal plans and invoices", content, row=row)

    @app.get("/app/workspaces/{workspace_id}/billing")
    async def billing_page(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id, admin=True)
        try:
            params = dict(request.query_params)
            if len(request.query_params.multi_items()) != len(params) or set(params) - {"invoice_id", "before_invoice_id", "before_history_revision"}:
                invalid()
            if "before_history_revision" in params:
                params["before_history_revision"] = int(params["before_history_revision"])
            body = Command.model_validate({"workspace_id": str(workspace_id), **params})
        except (ValidationError, ValueError):
            invalid()
        _, value = await call(session, workspace_id, **body.model_dump(mode="json", exclude_none=True, exclude={"workspace_id"}))
        return render(request, row, value)

    @app.post("/app/workspaces/{workspace_id}/billing")
    async def billing_change(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id, admin=True)
        values = await read_form(request)
        if row["role"] != "owner" or values.get("confirm") != "yes" or values.get("actor") != str(session.user_id):
            raise HTTPException(403, "Current owner confirmation required")
        try:
            change = json.loads(values["action"])
            if not isinstance(change, dict) or any(key in change for key in ("id", "revision", "consent")):
                invalid()
            required = ["action", "revision", "id", "actor", "confirm"]
            if change.get("action") == "subscribe":
                required += ["tax_label", "tax_bps", "rate_minor", "jurisdiction", "reference", "note"]
                change.update(tax_label=values["tax_label"], tax_bps=int(values["tax_bps"]), rate_minor=int(values["rate_minor"]))
                tax = {key: values[key] for key in ("jurisdiction", "reference", "note") if values[key] != ""}
                if tax:
                    change["tax_information"] = tax
            if change.get("action") == "adjust":
                required += ["amount_minor", "tax_treatment"]
                change.update(amount_minor=values["amount_minor"], tax_treatment=values["tax_treatment"])
            if change.get("action") in ("adjust", "reverse_adjustment"):
                required += ["reason"]
                change["reason"] = values["reason"]
            exact(values, *required)
            change.update(id=values["id"], revision=int(values["revision"]), consent=True)
            command = Command.model_validate({"workspace_id": str(workspace_id), "change": change})
        except (ValidationError, ValueError, KeyError, TypeError, RecursionError):
            invalid()
        _, result = await call(session, workspace_id, change=command.change.model_dump(mode="json", exclude_none=True))
        receipt = result["command_receipt"]
        notice = "The server confirmed decision " + receipt["id"] + " at revision " + str(receipt["revision"]) + "."
        return render(request, row, result, notice)

    @app.get("/app/workspaces/{workspace_id}/billing/invoices/{invoice_id}/export")
    async def invoice_export(request: Request, workspace_id: UUID, invoice_id: UUID):
        session, _ = await access(request, workspace_id, admin=True)
        report, _ = await call(session, workspace_id, invoice_id=str(invoice_id), export="json")
        file = report.export
        if file is None:
            bad_core()
        return Response(base64.b64decode(file.data, validate=True), media_type=file.mime, headers={
            "Cache-Control": "private, no-store", "Content-Disposition": 'attachment; filename="' + file.filename + '"',
            "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'; sandbox",
            "X-Content-SHA256": file.sha256,
        })

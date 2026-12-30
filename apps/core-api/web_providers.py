"""Session-bound personal provider controls for Python Web."""
import base64
from fastapi.responses import Response
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from web_ai import choice, e, exact, invalid, link, rows, text, uid

PAID = ["openai", "anthropic", "gemini", "openrouter", "compatible"]


def install_provider_forms(app, invoke, access, ui, action, hidden, read_form, redirect):
    route = "/app/workspaces/{workspace_id}/providers"
    core = "/v1/providers/"

    copies_route = "/app/workspaces/{workspace_id}/chat-copies"

    async def private_copies(session, workspace, operation, identifier=None, ciphertext=None):
        actor = str(session.user_id)
        result = await invoke(session, "POST", "/v1/chat/copies", {
            "actor_id":actor, "workspace_id":str(workspace), "action":operation, "id":identifier,
            "ciphertext":ciphertext, "confirm":operation in ("save","delete"),
        })
        if (not isinstance(result,dict) or result.get("workspace_id") != str(workspace)
                or result.get("actor_id") != actor or result.get("action") != operation
                or result.get("id") != identifier):
            raise HTTPException(502,"Copy scope changed. Refresh the index.")
        return result

    @app.get(copies_route)
    async def copies(request:Request, workspace_id:UUID):
        session, row = await access(request,workspace_id)
        result = await private_copies(session,workspace_id,"list")
        entries = rows(result["copies"],20)
        path = copies_route.format(workspace_id=workspace_id)
        account = hidden("actor",str(session.user_id))
        content = (f"<p>{len(entries)}/20 encrypted text copies · 1 MiB each. Download and open in "
                   "ThinkFrame Chat with your original passphrase. Keep that passphrase separately.</p>")
        if result.get("enabled") is True and len(entries)<20:
            content += action(request,path+"/save",account + hidden("id",str(uuid4())) +
                f'<label>Encrypted .tfc for this account and workspace<input data-copy-upload="{workspace_id}" '
                'type="file" accept=".tfc" required></label>'
                '<label>Verify locally<input type="password" required autocomplete="off" minlength="16" maxlength="256"></label>'
                '<label><input type="checkbox" name="confirm" required value="yes">Store this encrypted file until deleted</label>'
                '<output role="status"></output>',"Save private copy")
        elif not result.get("enabled"):
            content += "<p>New saves are disabled by policy.</p>"
        for item in entries:
            identity = account + hidden("id",uid(item["id"],upstream=True))
            content += ("<section><h2>"+e(item["created_at"])+"</h2><p>"+e(item["bytes"])+" bytes</p>"
                        + action(request,path+"/read",identity,"Download encrypted file")
                        + action(request,path+"/delete",identity +
                            '<label><input type="checkbox" name="confirm" value="yes" required>'
                            'Permanently delete this workspace copy</label>',"Delete copy")+"</section>")
        return ui(request,"Private chat copies",content,row=row)

    @app.post(copies_route+"/{operation}")
    async def manage_copy(request:Request, workspace_id:UUID, operation:str):
        choice(operation,["read","save","delete"])
        fields = await read_form(request,max_bytes=1600000 if operation=="save" else 2048)
        session,_ = await access(request,workspace_id)
        if fields.pop("actor",None)!=str(session.user_id):
            raise HTTPException(403,"Account changed")
        if operation!="read" and fields.pop("confirm",None)!="yes":
            invalid()
        encrypted = fields.pop("ciphertext",None) if operation=="save" else None
        exact(fields,"id")
        identifier = uid(fields["id"])
        if operation=="save" and (not encrypted or len(encrypted)>1398104):
            invalid()
        result = await private_copies(session,workspace_id,operation,identifier,encrypted)
        if operation=="read":
            try:
                raw = base64.b64decode(result["ciphertext"],validate=True)
                if not 80<=len(raw)<=1048576 or not raw.startswith(b"ThinkFrame private conversation v1\n"):
                    raise ValueError
            except (KeyError,TypeError,ValueError):
                raise HTTPException(502,"Copy unavailable") from None
            return Response(raw,media_type="application/octet-stream",headers={
                "Content-Disposition":'attachment; filename="thinkframe-conversation.tfc"',
                "Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff",
                "Content-Security-Policy":"default-src 'none'; sandbox",
            })
        return redirect(copies_route.format(workspace_id=workspace_id))

    @app.get(route)
    async def providers(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        path = route.format(workspace_id=workspace_id)

        def form(operation, content, label):
            return action(request, path + "/" + operation,
                          hidden("actor", str(session.user_id)) + content, label)

        policy = (await invoke(session, "GET", core + "policy"))["policy"]
        content = "<h2>Personal spending limits</h2><p>Paid access " + (
            "enabled" if policy["paid_enabled"] else "disabled") + ". No automatic paid fallback.</p>"
        limits = "".join(
            f'<label>{period.title()} USD<input type="number" min="0" step="0.0001" required '
            f'name="{period}" value="{e(policy.get(period + "_spend_limit_usd", 0))}"></label>'
            for period in ("daily", "monthly"))
        choices = "".join('<label><input type="checkbox" name="allow_'+provider+'" value="yes"'+
                          (' checked' if provider in policy.get("allowed_providers",[]) else '')+
                          '> '+provider+'</label>' for provider in PAID)
        content += form("policy", limits + hidden("revision",policy.get("updated_at") or "") +
                        "<fieldset><legend>Authorized paid providers</legend>"+choices+"</fieldset>" +
                        '<label>Paid access<select name="authorization" required>'
                        '<option value="">Choose</option><option value="off">Disable</option>'
                        '<option value="consent">I authorize paid requests within these limits</option>'
                        '</select></label>', "Save limits")
        destination=policy.get("compatible_destination") or {}
        options = "".join(f"<option>{provider}</option>" for provider in PAID if provider!="compatible")
        if destination:
            options += '<option value="compatible">Compatible · '+e(destination["origin"])+'</option>'

        content += "<h2>Personal paid keys</h2>" + form("key", hidden("revision",destination.get("revision","")) +
            f'<label>Provider<select name="provider">{options}</select></label>'
            '<label>Label<input name="label" required maxlength="64"></label>'
            '<label>API key<input type="password" name="secret" autocomplete="off" required maxlength="512"></label>',
            "Save encrypted key")
        for item in rows((await invoke(session, "GET", core + "byok"))["credentials"]):
            name = e(item["provider_key"]) + " · " + e(item["label"]) + " · ****" + e(item["secret_last4"])
            if item.get("requires_reentry"):
                name += " · Re-enter key"
            content += form("revoke", hidden("id", uid(item["id"], upstream=True)), "Revoke " + name)
        content += "<h2>One-message chat</h2>"
        for model in rows((await invoke(session, "GET", core + "models?workspace_id=" + str(workspace_id)))["models"]):
            provider = model["provider_key"]
            paid = provider != "local_llama_cpp"
            if paid and not policy["paid_enabled"]:
                continue
            fields = (hidden("max_tokens", str(min(256, model.get("max_output_tokens",256)))) + hidden("provider", provider) + hidden("model", model["model_id"])
                      + hidden("request_id", str(uuid4()))
                      + '<label>Message<textarea name="prompt" maxlength="8000" required></textarea></label>')
            if paid:
                cost = str(model["maximum_cost_usd"])
                fields += (hidden("maximum", cost) + '<label><input type="checkbox" name="consent" '
                           'value="yes" required>Reserve up to $' + e(cost) + ' using my key</label>')
            content += form("chat", fields, "Send to " + e(provider) + " · " + e(model["model_id"]))
        content += "<h2>Personal receipts</h2><p>Reserved amounts are held against budgets.</p>"
        page=await invoke(session,"GET",core+"usage")
        return receipt_view(request,session,row,path,page,content)

    @app.post(route+"/receipts/older")
    async def older(request:Request,workspace_id:UUID):
        fields=await read_form(request,max_bytes=2048)
        session,row=await access(request,workspace_id)
        exact(fields,"before","actor")
        if fields["actor"]!=str(session.user_id):
            raise HTTPException(403,"Account changed")
        path=route.format(workspace_id=workspace_id)
        page=await invoke(session,"POST",core+"usage/page",{"before":uid(fields["before"])})
        return receipt_view(request,session,row,path,page,link(path,"Latest receipts and provider settings"))

    def receipt_view(request,session,row,path,page,content):
        workspace_id=request.path_params["workspace_id"]
        if not page["receipts"]:
            content+="<p>No receipts on this page.</p>"
        for item in rows(page["receipts"]):
            scope = item.get("workspace_id")
            location = "Current workspace" if scope == str(workspace_id) else scope or "Workspace unavailable"
            content += "<details><summary>" + " · ".join(e(item[k]) for k in (
                "created_at", "provider_key", "model_id", "settlement_status", "estimated_cost_usd")) + " USD</summary>"
            content += "<p>"+e(location)+" · Receipt "+e(item["id"])+"</p>"
            if item.get("request_id"):
                content += "<p>Request "+e(item["request_id"])+"</p>"
            if item["settlement_status"] != "reserved":
                content += "<p>"+e(item["input_tokens"])+" in / "+e(item["output_tokens"])+" out</p>"
            content += "</details>"
        if page.get("next"):
            content+=action(request,path+"/receipts/older",hidden("actor",str(session.user_id))+hidden("before",uid(page["next"],upstream=True)),"Older receipts")
        return ui(request, "Personal providers", content, row=row)

    @app.post(route + "/{operation}")
    async def change(request: Request, workspace_id: UUID, operation: str):
        fields = await read_form(request)
        session, row = await access(request, workspace_id)
        if fields.pop("actor", None) != str(session.user_id):
            raise HTTPException(403, "Account changed")
        path = route.format(workspace_id=workspace_id)
        if operation == "key":
            exact(fields, "provider", "label", "secret","revision")
            await invoke(session, "POST", core + "byok", {
                "provider_key": choice(fields["provider"], PAID), "label": fields["label"],
                "destination_revision":fields["revision"] if fields["provider"]=="compatible" else None,
                "api_key": fields["secret"], "is_paid": True})
        elif operation == "revoke":
            exact(fields, "id")
            await invoke(session, "DELETE", core + "byok/" + uid(fields["id"]))
        elif operation == "policy":
            selected = [key for key in PAID if fields.pop("allow_"+key,None)=="yes"]
            exact(fields, "authorization", "daily", "monthly","revision")
            paid = choice(fields["authorization"], ["off", "consent"]) == "consent"
            if paid and not selected:
                raise HTTPException(400,"Select at least one paid provider")
            current = (await invoke(session, "GET", core + "policy"))["policy"]
            await invoke(session, "PUT", core + "policy", {
                "expected_updated_at":fields["revision"] or None,
                "default_mode": current["default_mode"], "paid_enabled": paid, "explicit_consent": paid,
                "daily_spend_limit_usd": fields["daily"], "monthly_spend_limit_usd": fields["monthly"],
                "allowed_providers": ["local_llama_cpp", "gemini_free"] + (selected if paid else [])})
        elif operation == "chat":
            provider = choice(fields.get("provider"), PAID + ["local_llama_cpp"])
            paid = provider in PAID
            exact(fields, "max_tokens", "provider", "model", "request_id", "prompt", *(["maximum", "consent"] if paid else []))
            if not fields["max_tokens"].isascii() or not fields["max_tokens"].isdigit() or len(fields["max_tokens"])>3 or not 1<=int(fields["max_tokens"])<=256:
                invalid()
            if paid and fields["consent"] != "yes":
                invalid()
            answer = await invoke(session, "POST", core + "chat", {
                "workspace_id": str(workspace_id), "request_id": uid(fields["request_id"]),
                "provider_key": provider, "model_id": fields["model"], "paid_consent": paid,
                "maximum_cost_usd": fields.get("maximum"), "max_tokens":int(fields["max_tokens"]),
                "messages": [{"role": "user", "content": text(fields["prompt"], 8000)}]})
            if (answer["provider_key"]!=provider or answer["model_id"]!=fields["model"]
                    or answer["finish_reason"] not in ("stop","length")):
                invalid()
            return ui(request, "Provider response", "<pre>" + e(answer["content"]) + "</pre>"
                      + ("<p>Output limit reached. The response is incomplete.</p>" if answer["finish_reason"]=="length" else "")
                      + "<p>Receipt " + e(uid(answer["receipt_id"],upstream=True)) + "</p>"
                      + link(path, "Review usage and settings"), row=row)
        else:
            invalid()
        return redirect(path)

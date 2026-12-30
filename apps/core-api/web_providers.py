"""Session-bound personal provider controls for Python Web."""
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from web_ai import choice, e, exact, invalid, link, rows, text, uid

PAID = ["openai", "anthropic", "gemini", "openrouter", "compatible"]


def install_provider_forms(app, invoke, access, ui, action, hidden, read_form, redirect):
    route = "/app/workspaces/{workspace_id}/providers"
    core = "/v1/providers/"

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
        content += form("policy", limits +
                        '<label>Paid access<select name="authorization" required>'
                        '<option value="">Choose</option><option value="off">Disable</option>'
                        '<option value="consent">I authorize paid requests within these limits</option>'
                        '</select></label>', "Save limits")
        options = "".join(f"<option>{provider}</option>" for provider in PAID)
        content += "<h2>Personal paid keys</h2>" + form("key",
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
        content += "<h2>Recent receipts</h2>"
        for item in rows((await invoke(session, "GET", core + "usage"))["receipts"]):
            content += "<p>" + " · ".join(e(item[k]) for k in (
                "provider_key", "model_id", "settlement_status", "estimated_cost_usd")) + " USD</p>"
        return ui(request, "Personal providers", content, row=row)

    @app.post(route + "/{operation}")
    async def change(request: Request, workspace_id: UUID, operation: str):
        fields = await read_form(request)
        session, row = await access(request, workspace_id)
        if fields.pop("actor", None) != str(session.user_id):
            raise HTTPException(403, "Account changed")
        path = route.format(workspace_id=workspace_id)
        if operation == "key":
            exact(fields, "provider", "label", "secret")
            await invoke(session, "POST", core + "byok", {
                "provider_key": choice(fields["provider"], PAID), "label": fields["label"],
                "api_key": fields["secret"], "is_paid": True})
        elif operation == "revoke":
            exact(fields, "id")
            await invoke(session, "DELETE", core + "byok/" + uid(fields["id"]))
        elif operation == "policy":
            exact(fields, "authorization", "daily", "monthly")
            paid = choice(fields["authorization"], ["off", "consent"]) == "consent"
            current = (await invoke(session, "GET", core + "policy"))["policy"]
            await invoke(session, "PUT", core + "policy", {
                "default_mode": current["default_mode"], "paid_enabled": paid, "explicit_consent": paid,
                "daily_spend_limit_usd": fields["daily"], "monthly_spend_limit_usd": fields["monthly"],
                "allowed_providers": ["local_llama_cpp", "gemini_free"] + (PAID if paid else [])})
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
            return ui(request, "Provider response", "<pre>" + e(answer["content"]) + "</pre>"
                      + link(path, "Review usage and settings"), row=row)
        else:
            invalid()
        return redirect(path)

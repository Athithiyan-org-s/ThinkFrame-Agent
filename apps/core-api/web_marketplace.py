"""Caller-authenticated publication and sharing forms over the library contract."""
import json
import re
from datetime import datetime, timezone
from uuid import UUID, uuid4

from fastapi import Request

from web_ai import (area, bad_core, choice, confirm, e, input_box, integer, invalid,
                    link, query, record, rows, select, text, uid)


def install_marketplace(app, *, scope, invoke, ui, action, hidden, read_form):
    def path(workspace, kind):
        return f"/app/workspaces/{workspace}/library/{kind}/governance"

    def encoded(value):
        return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)

    def decoded(value):
        def unique(pairs):
            if len(dict(pairs)) != len(pairs):
                invalid()
            return dict(pairs)
        try:
            result = json.loads(text(value, 32000), object_pairs_hook=unique)
            if not isinstance(result, dict):
                invalid()
            return result
        except (ValueError, RecursionError, UnicodeError):
            invalid()

    def bound(value, session, workspace, kind, command):
        value = record(value)
        actor = str(session.user_id)
        if (value.get("workspace_id"), value.get("actor_id"), value.get("kind")) != (workspace, actor, kind) or value.get("execution_authorized") is not False:
            bad_core()
        if any(type(value.get(key)) is not bool for key in ("can_admin", "history_complete", "recipients_complete")):
            bad_core()
        for entry in rows(value.get("entries"), 30):
            listing = record(entry.get("listing")); manifest = record(entry.get("manifest"))
            uid(entry.get("publisher"), upstream=True); uid(entry.get("source_id"), upstream=True)
            if (entry.get("own") != (entry["publisher"] == actor) or entry.get("can_manage") != entry.get("own")
                    or (entry.get("can_moderate") is True and value["can_admin"] is not True)
                    or manifest.get("kind") != kind or manifest.get("execution_authorized") is not False
                    or listing.get("publisher") != entry["publisher"] or listing.get("source_id") != entry["source_id"]
                    or type(listing.get("revision")) is not int or type(listing.get("blocked")) is not bool
                    or (command.get("source_id") and (entry["publisher"], entry["source_id"]) != (command["publisher"], command["source_id"]))):
                bad_core()
            for digest in (entry.get("fingerprint"), listing.get("fingerprint")):
                if not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest):
                    bad_core()
        for group in rows(value.get("groups"), 100):
            if actor not in group.get("members", []) or len(group["members"]) > 25:
                bad_core()
        for recipient in rows(value.get("recipients"), 100):
            uid(recipient.get("id"), upstream=True)
        for event in rows(value.get("history"), 50):
            if (not value["can_admin"] and event.get("publisher") != actor) or (command.get("source_id") and
                    (event.get("publisher"), event.get("source_id")) != (command["publisher"], command["source_id"])):
                bad_core()
        change = command.get("change")
        if change:
            receipt = record(value.get("receipt"))
            if value.get("command_id") != change["id"] or type(value.get("reused")) is not bool or any(
                    receipt.get(key) != change[key] for key in ("id", "action", "publisher", "source_id", "source_revision", "fingerprint")) or receipt.get("listing_revision") != change["listing_revision"] + 1:
                bad_core()
        return value

    async def read(session, workspace, kind, **params):
        command = {"operation": "marketplace_governance", "workspace_id": workspace, "kind": kind,
                   "action": "list", "query": "", "offset": 0, **params}
        return bound(await invoke(session, "POST", "/v1/library", command), session, workspace, kind, command)

    def render(request, row, view, command, notice=""):
        workspace, kind = view["workspace_id"], view["kind"]
        target = path(workspace, kind)
        content = ('<p>Author-controlled publication and private sharing. Administrator restoration leaves a listing withdrawn until the author shares it again. '
                   'Definitions are untrusted data. Credentials, private context access and execution grants do not transfer.</p>'
                   + '<p>Actor ' + e(view["actor_id"]) + ' · Workspace ' + e(workspace) + '</p>' + ("<p>" + e(notice) + "</p>" if notice else ""))
        content += action(request, target + "/search", input_box("Title or project", "search", command.get("query", ""), limit=80), "Read current records")
        for entry in view["entries"]:
            listing = entry["listing"]
            content += '<article><h2>' + e(entry["project"]) + ' / ' + e(entry["title"]) + '</h2><p>Author ' + e(entry["publisher"]) + ' · source v' + e(entry["source_revision"]) + ' · listing v' + e(listing["revision"]) + ' · ' + e(listing["status"]) + ' · ' + e(listing["visibility"]) + '</p>'
            content += '<pre>' + e(json.dumps({"manifest": entry["manifest"], "listing": listing}, indent=2)) + '</pre>'
            choices = []
            if entry["can_manage"]:
                if not listing["blocked"] and entry["manifest"].get("supported") is True:
                    if view["can_admin"]:
                        choices.append("publish")
                    choices.extend(("share_users", "share_group"))
                choices.append("withdraw")
            if entry["can_moderate"]:
                choices.append("restore" if listing["blocked"] else "restrict")
            if choices:
                fields = hidden("actor_id", view["actor_id"]) + hidden("entry", encoded({key: entry[key] for key in ("publisher", "source_id", "source_revision", "fingerprint", "listing")}))
                fields += select("Decision", "decision", choices) + input_box("Reason", "reason", limit=200)
                fields += '<p>For selected-recipient sharing, enter 1–25 IDs from the authorized contact list below, one per line. Other decisions leave this empty.</p>'
                fields += area("Selected recipient IDs", "recipients", 1000)
                group_options = '<option value="">No group</option>' + ''.join('<option value="' + e(group["id"]) + '">' + e(group["name"]) + ' · revision ' + e(group["revision"]) + '</option>' for group in view["groups"])
                fields += '<label>Existing private project group<select name="group">' + group_options + '</select></label>'
                fields += input_box("Private sharing expiry (ISO UTC, within 30 days; leave empty for workspace publication)", "expires_at", limit=40)
                content += action(request, target + "/prepare", fields, "Prepare exact decision")
            content += link(query(target, view="history", publisher=entry["publisher"], source=entry["source_id"]), "Read immutable governance history") + '</article>'
        content += '<details><summary>Authorized contacts and current private project membership</summary><p>Only member IDs and existing shared project names are available. ' + ('' if view["recipients_complete"] else 'This is a bounded contact page; later records contain additional contacts. ') + 'A group membership change requires renewed sharing.</p>'
        group_names = {group["id"]: group["name"] for group in view["groups"]}
        content += '<ul>' + ''.join('<li>' + e(person["id"]) + ' · ' + e(', '.join(group_names.get(identity, identity) for identity in person["groups"]) or 'workspace contact') + '</li>' for person in view["recipients"]) + '</ul>'
        content += '<pre>' + e(json.dumps(view["groups"], indent=2)) + '</pre></details>'
        content += '<details><summary>Governance history</summary><pre>' + e(json.dumps(view["history"], indent=2)) + '</pre></details>'
        step = 50 if command["action"] == "history" else 30
        more = not view["history_complete"] if command["action"] == "history" else len(view["entries"]) == 30 or not view["recipients_complete"]
        for delta, title in ((-step, "Previous records"), (step, "Next records and contacts")):
            offset = command["offset"] + delta
            if 0 <= offset <= 30000 and (delta < 0 or more):
                content += link(query(target, view=command["action"], search=command["query"], offset=offset,
                                      **({"publisher": command["publisher"], "source": command["source_id"]} if command.get("source_id") else {})), title)
        content += link(target, "Read all current publication records")
        return ui(request, "Marketplace governance", content, row=row)

    @app.get("/app/workspaces/{workspace_id}/library/{kind}/governance")
    async def page(request: Request, workspace_id: UUID, kind: str, view: str = "list", search: str = "", offset: int = 0, publisher: UUID | None = None, source: UUID | None = None):
        session, row = await scope(request, workspace_id, kind)
        choice(kind, ("agent", "workflow")); choice(view, ("list", "history"))
        if len(search) > 80 or not 0 <= offset <= 30000 or (publisher is None) != (source is None) or view == "history" and source is None:
            invalid()
        command = {"action": view, "query": search, "offset": offset, **({"publisher": str(publisher), "source_id": str(source)} if source else {})}
        value = await read(session, str(workspace_id), kind, **command)
        return render(request, row, value, command)

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/governance/search")
    async def search(request: Request, workspace_id: UUID, kind: str):
        session, row = await scope(request, workspace_id, kind)
        choice(kind, ("agent", "workflow"))
        fields = await read_form(request); search = fields.get("search", "")
        if len(search) > 80:
            invalid()
        command = {"action": "list", "query": search, "offset": 0}
        return render(request, row, await read(session, str(workspace_id), kind, **command), command)

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/governance/prepare")
    async def prepare(request: Request, workspace_id: UUID, kind: str):
        session, row = await scope(request, workspace_id, kind)
        choice(kind, ("agent", "workflow"))
        fields = await read_form(request)
        if fields.get("actor_id") != str(session.user_id):
            invalid()
        workspace = str(workspace_id); selected = decoded(fields.get("entry", ""))
        current = await read(session, workspace, kind, publisher=uid(selected.get("publisher")), source_id=uid(selected.get("source_id")))
        if len(current["entries"]) != 1:
            invalid()
        entry = current["entries"][0]
        if any(entry[key] != selected.get(key) for key in ("publisher", "source_id", "source_revision", "fingerprint", "listing")):
            invalid()
        operation = choice(fields.get("decision"), ("publish", "share_users", "share_group", "withdraw", "restrict", "restore"))
        reviewed = entry["listing"] if operation in ("restrict", "restore") else entry
        if (operation in ("restrict", "restore") and not entry["can_moderate"]) or (operation not in ("restrict", "restore") and not entry["can_manage"]):
            invalid()
        change = {"id": str(uuid4()), "action": operation, "publisher": entry["publisher"], "source_id": entry["source_id"],
                  "source_revision": reviewed["source_revision"], "fingerprint": reviewed["fingerprint"], "listing_revision": entry["listing"]["revision"],
                  "consent": True, "reason": text(fields.get("reason"), 800).strip()}
        if len(change["reason"]) > 200:
            invalid()
        if operation in ("publish", "share_users", "share_group"):
            recipients = [uid(value.strip()) for value in fields.get("recipients", "").splitlines() if value.strip()]
            group = next((group for group in current["groups"] if group["id"] == fields.get("group")), None)
            if len(recipients) > 25 or len(set(recipients)) != len(recipients) or operation == "share_users" and not recipients or operation == "share_group" and not group:
                invalid()
            expiry = None
            if operation != "publish":
                try:
                    parsed = datetime.fromisoformat(text(fields.get("expires_at"), 40).replace("Z", "+00:00"))
                    if parsed.tzinfo is None:
                        invalid()
                    expiry = parsed.astimezone(timezone.utc).isoformat()
                except ValueError:
                    invalid()
            if (operation != "share_users" and recipients) or (operation != "share_group" and fields.get("group")) or (operation == "publish" and fields.get("expires_at")):
                invalid()
            change.update(recipients=recipients, group_id=group["id"] if operation == "share_group" else None,
                          group_revision=group["revision"] if operation == "share_group" else None,
                          members_digest=group["members_digest"] if operation == "share_group" else None, expires_at=expiry)
        elif any(fields.get(key) for key in ("recipients", "group", "expires_at")):
            invalid()
        source = None
        if operation not in ("restrict", "restore"):
            history = rows(await invoke(session, "POST", "/v1/library", {"operation": "history", "workspace_id": workspace, "kind": kind,
                                                                          "id": entry["source_id"], "offset": 0}, array=True), 30)
            if not history or any((version.get("workspace_id"), version.get("actor_id"), version.get("kind"), version.get("id")) !=
                                  (workspace, str(session.user_id), kind, entry["source_id"]) for version in history) or history[0].get("revision") != entry["source_revision"]:
                bad_core()
            source = history[0]
        bundle = {"actor_id": str(session.user_id), "workspace_id": workspace, "kind": kind, "change": change}
        content = '<p>Review the exact source, listing revision, audience, expiry and reason. Private group membership changes require renewed sharing. Existing installed copies survive withdrawal. Administrative restoration leaves a withdrawn listing.</p>'
        content += '<pre>' + e(json.dumps({"source": source, "manifest": entry["manifest"], "listing": entry["listing"], "decision": bundle}, indent=2)) + '</pre>'
        content += action(request, path(workspace, kind) + "/confirm", hidden("draft", encoded(bundle)) + confirm("I confirm this exact template version, audience and governance decision. No execution grants transfer."), "Submit confirmed decision")
        return ui(request, "Review marketplace decision", content, row=row)

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/governance/confirm")
    async def submit(request: Request, workspace_id: UUID, kind: str):
        session, row = await scope(request, workspace_id, kind)
        choice(kind, ("agent", "workflow")); fields = await read_form(request)
        if fields.get("confirm") != "yes":
            invalid()
        bundle = decoded(fields.get("draft", "")); workspace = str(workspace_id)
        if (bundle.get("actor_id"), bundle.get("workspace_id"), bundle.get("kind")) != (str(session.user_id), workspace, kind):
            invalid()
        change = record(bundle.get("change"))
        command = {"action": "list", "query": "", "offset": 0, "change": change}
        value = await read(session, workspace, kind, **command)
        return render(request, row, value, command, "Exact command receipt confirmed. Current listing refreshed; no mutation retry was sent.")

"""CSRF-protected presentation for retained source lifecycle and citations."""
import hashlib
import json
from datetime import datetime, timezone
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from pydantic import ValidationError

from knowledge_lifecycle_contracts import KnowledgeLifecycleCommand, KnowledgeLifecycleReport
from web_ai import bad_core, choice, confirm, e, exact, invalid, link, query, uid


def install_knowledge_lifecycle_forms(app, *, invoke, access, ui, action, hidden, read_form):
    def path(workspace):
        return f"/app/workspaces/{workspace}/knowledge/lifecycle"

    def checked(raw, body, actor):
        try:
            value = KnowledgeLifecycleReport.model_validate(raw)
            mutation = body.action in ("retention", "forget")
            if ((value.workspace_id, value.actor_id, value.action, value.command_id, value.source_kind, value.source_id)
                    != (body.workspace_id, actor, body.action, body.command_id, body.source_kind, body.source_id)
                    or value.reused and not mutation or (value.receipt is not None) != mutation
                    or any(row.workspace_id != body.workspace_id for row in value.sources)
                    or len({(row.source_kind, row.source_id) for row in value.sources}) != len(value.sources)):
                raise ValueError()
            def target(row):
                return (row.workspace_id, row.source_kind, row.source_id) == (body.workspace_id, body.source_kind, body.source_id)
            def cursor(row):
                return row.created_at, row.source_kind, row.source_id
            if value.source and not target(value.source):
                raise ValueError()
            if any((source.visibility == "private" or source.state == "expired") and source.author_id != actor
                   for source in [*value.sources, *([value.source] if value.source else [])]):
                raise ValueError()
            if ((body.action == "read" or body.action == "retention" and not value.reused) and value.source is None or body.action == "forget" and value.source is not None
                    or body.action != "citation" and value.citation is not None):
                raise ValueError()
            if body.action == "list":
                keys = [cursor(row) for row in value.sources]
                if (value.source is not None or keys != sorted(keys, reverse=True)
                        or body.before and any(key >= cursor(body.before) for key in keys)
                        or value.next_cursor and (len(keys) != 50 or cursor(value.next_cursor) != keys[-1])):
                    raise ValueError()
            elif value.sources or value.next_cursor:
                raise ValueError()
            all_receipts = list(value.history) + ([value.receipt] if value.receipt else [])
            for receipt in all_receipts:
                if ((receipt.workspace_id, receipt.actor_id) != (body.workspace_id, actor)
                        or receipt.revision != receipt.previous_revision + 1
                        or (receipt.action == "forget") != receipt.payload_erased
                        or (receipt.action == "forget") != (receipt.expires_at is None)):
                    raise ValueError()
            if len({row.command_id for row in value.history}) != len(value.history):
                raise ValueError()
            if mutation:
                receipt = value.receipt
                if (not target(receipt) or (receipt.command_id, receipt.action, receipt.source_digest, receipt.previous_revision)
                        != (body.command_id, body.action, body.source_digest, body.expected_revision)
                        or body.action == "retention" and receipt.expires_at != body.expires_at
                        or value.source and (value.source.source_digest != receipt.source_digest or value.source.lifecycle_revision < receipt.revision
                            or value.source.lifecycle_revision == receipt.revision and value.source.expires_at != receipt.expires_at)):
                    raise ValueError()
            if body.action == "citation":
                source, citation = value.source, value.citation
                if (not source or not citation or source.state != "live" or source.source_kind != "document"
                        or (citation.document_id, citation.workspace_id, citation.author_id, citation.revision, citation.ordinal,
                            citation.title, citation.visibility, citation.created_at, citation.expires_at)
                        != (body.source_id, body.workspace_id, source.author_id, source.source_digest, body.ordinal,
                            source.label, source.visibility, source.created_at, source.expires_at)
                        or citation.ordinal >= source.chunk_count or citation.end_character - citation.start_character != len(citation.content)
                        or hashlib.sha256(citation.content.encode()).hexdigest() != citation.content_digest):
                    raise ValueError()
            return value.model_dump(mode="json")
        except (ValidationError, ValueError, TypeError, KeyError):
            bad_core()

    async def call(session, command):
        body = KnowledgeLifecycleCommand.model_validate(command)
        raw = await invoke(session, "POST", "/v1/knowledge-lifecycle", body.model_dump(mode="json", exclude_none=True))
        return checked(raw, body, session.user_id)

    def source_summary(source):
        return ("<h2>" + e(source["label"]) + "</h2><p>" + e(source["source_kind"]) + " · " + e(source["source_id"]) + " · " + e(source["visibility"]) + " · " + e(source["state"]) + "</p>"
            "<p>Author " + e(source["author_id"]) + " · Source digest " + e(source["source_digest"]) + " · Lifecycle revision " + str(source["lifecycle_revision"]) + "</p>"
            "<p>Created " + e(source["created_at"]) + " · Expires " + e(source["expires_at"]) + " · Retention ceiling " + e(source["retention_ceiling"]) + "</p>"
            "<p>" + str(source["chunk_count"]) + " retained excerpts · " + e(source["media_type"] or "Memory metadata") + " · Changes " + ("permitted by current backend policy" if source["editable"] else "unavailable for this caller") + "</p>")

    def render_report(request, row, value, notice=""):
        target = path(value["workspace_id"])
        content = link(target, "Read newest retained sources") + link(target.rsplit("/", 1)[0], "Knowledge ingestion and search")
        content += "<p>Review original source retention and exact citation evidence. Separately approved historical model or provider copies keep their own retention policies. These controls never authorize execution or context transfer.</p>"
        if notice:
            content += '<p role="status">' + e(notice) + "</p>"
        content += '<form class="web-form" method="get" action="' + target + '"><label>Source kind<select name="source_kind"><option value="document">Document</option><option value="memory">Memory</option></select></label><label>Known source UUID<input name="source_id" required pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}"></label><button>Read exact source metadata</button></form>'
        if value["action"] == "list":
            content += "<p>At most 50 authorized sources appear on each page in server order. Expired originals expose metadata only until maintenance removes them.</p>"
            if not value["sources"]:
                content += "<p>No source metadata is available on this page.</p>"
            for source in value["sources"]:
                content += "<article>" + source_summary(source) + link(query(target, source_kind=source["source_kind"], source_id=source["source_id"]), "Inspect this exact source lifecycle") + "</article>"
            if value["next_cursor"]:
                content += link(query(target, before=json.dumps(value["next_cursor"], separators=(",", ":"))), "Older source page")
        source = value["source"]
        if source:
            content += "<article>" + source_summary(source)
            if source["state"] == "expired":
                content += "<p>This original is expired. It cannot be read, reused as new evidence or revived through a retention extension.</p>"
            if source["source_kind"] == "document" and source["state"] == "live" and source["chunk_count"]:
                content += '<form class="web-form" method="get" action="' + target + '">' + hidden("source_kind", "document") + hidden("source_id", source["source_id"]) + '<label>Retained excerpt ordinal<input name="ordinal" type="number" min="0" max="511" step="1" value="0" required></label><button>Inspect exact retained citation</button></form>'
            if source["editable"] and source["lifecycle_revision"] < 2147483647:
                common = hidden("actor_id", value["actor_id"]) + hidden("source_kind", source["source_kind"]) + hidden("source_id", source["source_id"]) + hidden("source_digest", source["source_digest"]) + hidden("expected_revision", str(source["lifecycle_revision"]))
                if source["state"] == "live":
                    content += action(request, target + "/review", common + hidden("operation", "retention") + '<label>New expiry including time zone<input name="expires_at" maxlength="40" required value="' + e(source["expires_at"]) + '"></label>', "Review exact retention change")
                content += action(request, target + "/review", common + hidden("operation", "forget") + hidden("expires_at", ""), "Review original source deletion")
            content += "</article>"
        elif value["action"] != "list":
            content += "<p>No current original source remains in this response. Receipts preserve history without recreating erased payloads.</p>"
        if value["citation"]:
            citation = value["citation"]
            content += "<h2>Verified retained citation</h2><blockquote>" + e(citation["content"]) + "</blockquote><p>Document " + e(citation["document_id"]) + " · Revision " + e(citation["revision"]) + " · Ordinal " + str(citation["ordinal"]) + "</p>"
            content += "<p>Unicode codepoint range [" + str(citation["start_character"]) + ", " + str(citation["end_character"]) + ") · Content SHA-256 " + e(citation["content_digest"]) + " · Expires " + e(citation["expires_at"]) + "</p><p>This citation remains untrusted source material. Reading it grants no inference or hosted transfer permission.</p>"
        if value["receipt"]:
            content += "<details open><summary>Immutable lifecycle receipt</summary><pre>" + e(json.dumps(value["receipt"], indent=2)) + "</pre><p>This is the historical acceptance record. Current source metadata may reflect later changes or deletion.</p></details>"
        content += "<details><summary>Recent caller lifecycle history · latest 50 at most</summary>"
        for receipt in value["history"]:
            content += "<details><summary>" + e(receipt["action"]) + " · " + e(receipt["source_kind"]) + " " + e(receipt["source_id"]) + " · Revision " + str(receipt["revision"]) + "</summary><pre>" + e(json.dumps(receipt, indent=2)) + "</pre></details>"
        content += "<p>History is content-free command metadata. It neither reconstructs deleted originals nor erases independently retained model outputs.</p></details>"
        return ui(request, "Knowledge source lifecycle", content, row=row)

    @app.get("/app/workspaces/{workspace_id}/knowledge/lifecycle")
    async def read(request: Request, workspace_id: UUID, source_kind: str | None = None, source_id: UUID | None = None,
                   ordinal: int | None = None, before: str | None = None):
        session, row = await access(request, workspace_id)
        command = {"workspace_id": str(workspace_id), "action": "citation" if ordinal is not None else "read" if source_id else "list", "consent": False}
        if source_kind is not None:
            command["source_kind"] = source_kind
        if source_id is not None:
            command["source_id"] = str(source_id)
        if ordinal is not None:
            command["ordinal"] = ordinal
        try:
            if before is not None:
                if len(before.encode()) > 512:
                    invalid()
                command["before"] = json.loads(before)
            KnowledgeLifecycleCommand.model_validate(command)
        except (ValidationError, ValueError, TypeError, RecursionError):
            invalid()
        return render_report(request, row, await call(session, command))

    @app.post("/app/workspaces/{workspace_id}/knowledge/lifecycle/review")
    async def prepare(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        values = await read_form(request)
        exact(values, "actor_id", "source_kind", "source_id", "source_digest", "expected_revision", "operation", "expires_at")
        if values["actor_id"] != str(session.user_id):
            raise HTTPException(409, "The signed-in actor changed; reload this source")
        operation = choice(values["operation"], ("retention", "forget"))
        try:
            command = KnowledgeLifecycleCommand.model_validate({"workspace_id": str(workspace_id), "action": operation,
                "command_id": str(uuid4()), "source_kind": values["source_kind"], "source_id": uid(values["source_id"]),
                "source_digest": values["source_digest"], "expected_revision": int(values["expected_revision"]),
                **({"expires_at": values["expires_at"]} if operation == "retention" else {}), "consent": True})
        except (ValidationError, ValueError):
            invalid()
        current = await call(session, {"workspace_id": str(workspace_id), "action": "read", "source_kind": command.source_kind, "source_id": str(command.source_id), "consent": False})
        source = current["source"]
        if (not source or not source["editable"] or source["source_digest"] != command.source_digest or source["lifecycle_revision"] != command.expected_revision
                or operation == "retention" and (source["state"] != "live" or command.expires_at <= datetime.now(timezone.utc)
                    or command.expires_at > datetime.fromisoformat(source["retention_ceiling"])
                    or command.expires_at == datetime.fromisoformat(source["expires_at"]))):
            raise HTTPException(409, "Source availability, lifecycle revision or retention ceiling changed")
        payload = command.model_dump(mode="json", exclude_none=True)
        content = source_summary(source) + "<p>Review this exact caller-bound source change. Original deletion includes its chunks and retrieval index. Separately approved historical copies keep their existing retention policies. Expired or deleted sources cannot be revived.</p><pre>" + e(json.dumps(payload, indent=2)) + "</pre>"
        content += action(request, path(workspace_id) + "/confirm", hidden("actor_id", str(session.user_id)) + hidden("command", json.dumps(payload, separators=(",", ":"))) + confirm("Confirm this exact source digest, lifecycle revision and requested change"), "Confirm exact lifecycle change")
        return ui(request, "Review source lifecycle change", content + link(path(workspace_id), "Discard review and read retained sources"), row=row)

    @app.post("/app/workspaces/{workspace_id}/knowledge/lifecycle/confirm")
    async def mutate(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        values = await read_form(request)
        exact(values, "actor_id", "command", "confirm")
        if values["actor_id"] != str(session.user_id) or values["confirm"] != "yes":
            raise HTTPException(409, "Exact actor and lifecycle confirmation required")
        try:
            command = KnowledgeLifecycleCommand.model_validate_json(values["command"])
        except ValidationError:
            invalid()
        if command.workspace_id != workspace_id or command.action not in ("retention", "forget"):
            invalid()
        try:
            result = await call(session, command.model_dump(mode="json", exclude_none=True))
        except HTTPException:
            return ui(request, "Lifecycle change unconfirmed", "<p>Command " + e(command.command_id) + " returned no confirmed receipt. No mutation was retried.</p>" + link(query(path(workspace_id), source_kind=command.source_kind, source_id=command.source_id), "Read current source metadata") + link(path(workspace_id), "Read recent lifecycle history"), row=row)
        return render_report(request, row, result, "Exact immutable lifecycle receipt confirmed. Current source metadata may have advanced or disappeared after this historical command.")

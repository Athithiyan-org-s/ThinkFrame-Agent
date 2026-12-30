"""Python UI for explicit, caller-scoped AI core contracts.

The public web process never imports provider transports or database brokers.
Only the core may authorize or execute a request. Synthetic execution remains
restricted to the existing disposable GitHub-hosted environment.
"""

import json
from execution_json import decode_execution_json
import os
import re
from datetime import UTC, datetime, timedelta
from html import escape
from urllib.parse import quote, urlencode
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from fastapi.responses import JSONResponse

from knowledge_index_review import IndexReceipt, IndexReview
from local_prompt_accounting import PromptAccounting
from workflow_evidence import citation_options, workflow_prompt
from web_stream import RunStreams, panel

MODELS = ("fixture/alpha", "fixture/beta", "fixture/slow")
TERMINAL = {"succeeded", "failed", "cancelled", "reconciliation_required"}
STATES = TERMINAL | {"queued", "running"}
PROVIDERS = ("gemini", "openrouter", "groq", "deepseek")
ROOT_RESOURCE_FIELDS = (
    ('local_input_tokens','local_input','Local input','tokens',1,1,65536),
    ('local_output_tokens','local_output','Local output','tokens',1,1,5120),
    ('gemini_total_tokens','gemini_total','Gemini total','tokens',1,2,4001280),
    ('media_requests','media_requests','Media requests','operations',1,1,14),
    ('media_wall_seconds','media_generation_wall','Media processing wall time','seconds',1000,1,3220),
    ('media_cpu_seconds','media_cpu_budget','Media CPU budget','seconds',1000,1,6160),
    ('media_storage_bytes','media_storage','Media storage','bytes',1,44,7340032),
)
MODALITIES = ("text", "image", "audio", "video", "file", "embeddings", "rerank", "speech", "transcription", "decisions")
FEATURES = {"media":"Private media", "creative": "Creative", "integrations": "Integrations", "research": "Research", "coding": "Coding", "documents": "Documents", "data": "Data analysis", "chat": "Chat", "compare": "Compare", "agents": "Agent Studio", "agent-teams": "Agent teams", "workflows": "Workflows", "approvals": "Approvals", "local-ai": "Local AI", "gemini-chat": "Gemini chat", "gemini-compare": "Gemini comparison", "gemini-agents": "Gemini Agent Studio", "gemini-context": "Gemini private context", "knowledge": "Knowledge and memory", "ai-settings": "Gemini connection", "activity": "Workspace activity", "usage": "Workspace usage", "team": "Workspace team", "settings": "Workspace settings"}
FEATURES["marketplace"] = "Templates and marketplace"
FEATURES["training"] = "My training requests"
FEATURES.update(objectives="Objectives", projects="Projects", library="Workspace library")
FEATURES["chat-copies"] = "Private chat copies"
FEATURES["providers"] = "Personal providers"


def neural_execution_label(facts,job):
    if not isinstance(facts,dict) or facts.get("job_id")!=job:
        return "Independent process release information unavailable."
    fields=("processing_state","release_state","publication_state","settlement_state")
    if any(not isinstance(facts.get(key),str) for key in fields):
        return "Independent process release information unavailable."
    label=" · ".join(name+": "+facts[key].replace("_"," ") for name,key in zip(
        ("Processing","Release","Publication","Settlement"),fields))
    label+=f" · {facts.get('confirmed_attempts','?')} of {facts.get('attempts','?')} attempts confirmed"
    label+=f"; {facts.get('primary_holds','?')} primary and {facts.get('delegated_holds','?')} delegated holds retained."
    if facts.get("reconciliation_required") is True:
        label+=" Reconciliation required; native release is not inferred."
    if facts.get("replacement_state")=="review_required":
        label+=" Fresh exact replacement review available; not an automatic retry."
    if facts.get("replacement_state")=="blocked":
        label+=" Replacement not authorized."
    return label


def e(value: object) -> str:
    return escape(str(value), quote=True)


def link(path: str, label: object) -> str:
    return f'<a href="{e(path)}">{e(label)}</a>'


def query(path: str, **params) -> str:
    return path + "?" + urlencode(params)


def invalid():
    raise HTTPException(400, "Invalid form or filter")


def bad_core():
    raise HTTPException(502, "Unexpected core response. Reload before retrying.")


def table_profile_view(source, profile):
    from local_tasks import profile_csv

    try:
        expected = profile_csv(source)
    except ValueError:
        bad_core()
    # The direct command may omit null summary fields. Reject integer-like
    # booleans and bind every column to the table the user actually submitted.
    if not any(json.dumps(profile, sort_keys=True, allow_nan=False) ==
               json.dumps(expected.model_dump(exclude_none=omit), sort_keys=True)
               for omit in (True, False)):
        bad_core()
    body = ""
    for field in expected.columns:
        body += (f'<tr><th scope="row">{e(field.name)}</th><td>{field.numeric}</td><td>{field.other}</td>'
                 f'<td>{field.missing} <meter aria-label="Missing cells in {e(field.name)}" '
                 f'min="0" max="{expected.rows}" value="{field.missing}"></meter></td>'
                 f'<td>{e(field.minimum or "–")}</td><td>{e(field.maximum or "–")}</td><td>{e(field.mean or "–")}</td></tr>')
    return ('<h2>Computed CSV profile</h2><table>'
            f'<caption>{expected.rows} rows. Minimum, maximum and mean use numeric cells only.</caption>'
            '<thead><tr><th scope="col">Column</th><th scope="col">Numeric</th><th scope="col">Other</th>'
            '<th scope="col">Missing</th><th scope="col">Minimum</th><th scope="col">Maximum</th>'
            '<th scope="col">Mean</th></tr></thead><tbody>'+body+'</tbody></table>')


def uid(value: object, *, upstream=False) -> str:
    try:
        if isinstance(value, str) and str(UUID(value)) == value:
            return value
    except ValueError:
        pass
    bad_core() if upstream else invalid()


def text(value: object, limit: int) -> str:
    if not isinstance(value, str) or not value.strip() or len(value.encode("utf-8")) > limit:
        invalid()
    return value


def choice(value: object, choices) -> str:
    if value not in choices:
        invalid()
    return value


def integer(value: str, low: int, high: int) -> int:
    if not re.fullmatch(r"[0-9]{1,10}", value or "") or not low <= int(value) <= high:
        invalid()
    return int(value)


def exact(values: dict, *keys: str) -> None:
    if set(values) != set(keys):
        invalid()


def rows(value: object, maximum=100) -> list:
    if not isinstance(value, list) or len(value) > maximum or any(not isinstance(row, dict) for row in value):
        bad_core()
    return value


def record(value: object) -> dict:
    if not isinstance(value, dict):
        bad_core()
    return value


def citation_section(report):
    lines = report.get("citation_review")
    if not lines:
        return ""
    if not isinstance(lines, list) or len(lines) > 114 or any(not isinstance(line, str) for line in lines):
        bad_core()
    return ('<details><summary>Source references</summary><p>' + e(lines[0]) + '</p>'
            + listing([e(line) for line in lines[1:]]) + '</details>')


def deliverable_review(value, workspace, actor, objective, version):
    page = record(value)
    scope = (workspace, actor, objective)
    def check_scope(item):
        if (item.get("workspace_id"), item.get("actor_id"), item.get("objective_id")) != scope:
            bad_core()
    check_scope(page)
    if type(page.get("version")) is not int or page["version"] != version or type(page.get("at_limit")) is not bool:
        bad_core()
    items = []
    for item in rows(page.get("items"), 50):
        check_scope(item)
        plan = uid(item.get("plan_id"), upstream=True)
        if item.get("status") not in ("draft", "published") or not isinstance(item.get("title"), str):
            bad_core()
        label = item["title"] + " · " + item["status"] + " · plan " + plan
        revision = item.get("objective_version")
        if "objective_version" in item and (type(revision) is not int or not 1 <= revision <= version):
            bad_core()
        label += f" · objective revision {revision}" if revision else " · objective revision unconfirmed"
        if any(key in item for key in ("steps_total", "steps_succeeded", "steps_failed", "steps_skipped",
                                       "required_total", "required_succeeded")):
            total, passed = item.get("steps_total"), item.get("steps_succeeded")
            if type(total) is not int or type(passed) is not int or not 1 <= total <= 50 or not 0 <= passed <= total:
                bad_core()
            label += f" · {passed} of {total} linked steps succeeded"
            if "steps_failed" in item or "steps_skipped" in item:
                failed, skipped = item.get("steps_failed"), item.get("steps_skipped")
                if (type(failed) is not int or type(skipped) is not int or min(failed, skipped) < 0
                        or passed + failed + skipped != total):
                    bad_core()
                label += f" · {failed} failed · {skipped} skipped"
            if "required_total" in item or "required_succeeded" in item:
                required, met = item.get("required_total"), item.get("required_succeeded")
                if (revision is None or type(required) is not int or type(met) is not int
                        or not 1 <= required <= total or not 0 <= met <= min(passed, required)
                        or required - met > total - passed):
                    bad_core()
                label += f" · {met} of {required} required steps succeeded"
        if item["status"] == "published":
            receipt = item.get("publication_receipt_digest")
            if not isinstance(receipt, str) or not re.fullmatch("[a-f0-9]{64}", receipt):
                bad_core()
            label += " · receipt " + receipt
        items.append("<li>" + e(label) + "</li>")
    summary = page.get("run_summary")
    if summary is not None and (not isinstance(summary, str) or not 1 <= len(summary) <= 128):
        bad_core()
    limit = "<p>" + e(summary) + "</p>" if summary else ""
    if page["at_limit"]:
        limit += "<p>Only the latest 50 records were checked.</p>"
    return limit + ("<ul>" + "".join(items) + "</ul>" if items else "<p>No recent results to display.</p>")


def model_handoff(value, run_id):
    history = record(value)
    if history.get("run_id") != run_id or type(history.get("context_bound")) is not bool:
        bad_core()
    labels = []
    previous = 4
    for row in rows(history.get("attempts"), 3):
        attempt = row.get("attempt")
        if (type(attempt) is not int or not 1 <= attempt < previous
                or type(row.get("expired")) is not bool or "published" not in row
                or (row["published"] is not None and not isinstance(row["published"], str))):
            bad_core()
        previous = attempt
        status = ("selection published" if row["published"] is not None else
                  "lease expired without confirmation" if row["expired"] else "awaiting publication")
        labels.append(f"Attempt {attempt} · {status}")
    binding = "Listener profile bound." if history["context_bound"] else "No listener profile bound."
    return '<p>' + e((". ".join(labels) or "No worker switch recorded") + ". " + binding) + '</p>'


def bound(value: object, workspace: str, identifier: str | None = None) -> dict:
    row = record(value)
    if row.get("workspace_id") != workspace or (identifier is not None and row.get("id") != identifier):
        bad_core()
    uid(row.get("id"), upstream=True)
    return row


def input_box(label, name, value="", *, kind="text", limit=120, min_value=None, max_value=None):
    limits = f'maxlength="{limit}"' if kind != "number" else f'min="{min_value}" max="{max_value}" step="1"'
    return f'<label>{e(label)}<input name="{name}" type="{kind}" value="{e(value)}" {limits} required></label>'


LINE_TOOLS = ('text_stats', 'sha256', 'json_keys')


def line_plan(tool, source):
    lines = source.replace('\r\n', '\n').removesuffix('\n').split('\n')
    if (tool not in LINE_TOOLS or len(source) > 8192 or not 2 <= len(lines) <= 8
            or any(not line.strip() or '\x00' in line or len(line.encode()) > 8192 for line in lines)):
        invalid()
    plan = json.dumps([{'id': f'node_{i}', 'tool': tool, 'input': value}
                       for i, value in enumerate(lines, 1)], indent=2, ensure_ascii=False)
    if len(plan) > 16000 or len(plan.encode()) > 30000:
        invalid()
    return plan


def area(label, name, limit, value=""):
    return f'<label>{e(label)}<textarea name="{name}" maxlength="{limit}" rows="5" required>{e(value)}</textarea></label>'


def select(label, name, options, selected=None):
    return f'<label>{e(label)}<select name="{name}" required>' + "".join(
        f'<option value="{e(value)}"{" selected" if value == selected else ""}>{e(value)}</option>' for value in options
    ) + '</select></label>'


def evidence_fields(review):
    targets = rows(review["targets"], 11)
    fields = "<p>Assign each original source to a required local output. Other steps can use released results. Saving creates a revision without running it. Review any prior clarification answers again.</p>"
    for index, source in enumerate(rows(review["sources"], 12)):
        fields += f'<label>{e(source["label"])}<select name="target_{index}" required><option value="">Choose a required output</option>'
        for target in targets:
            selected = " selected" if source["selected"] == target["id"] else ""
            fields += f'<option value="{e(target["id"])}"{selected}>{e(target["label"])}</option>'
        fields += "</select></label>"
    return fields


def confirm(label="Confirm action"):
    return f'<label><input type="checkbox" name="confirm" value="yes" required>{e(label)}</label>'


def listing(items):
    return '<ul>' + ''.join('<li>' + item + '</li>' for item in items) + '</ul>' if items else '<p>No records yet.</p>'


def offline_available():
    return (os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED") == "true"
            and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.getenv("SUPABASE_URL", "").rstrip("/") in {"http://127.0.0.1:55433", "http://localhost:55433"})


def knowledge_available():
    return offline_available() or (os.getenv('PYTHON_SEMANTIC_KNOWLEDGE_ENABLED') == 'true'
        and os.getenv('PYTHON_OFFLINE_EXECUTION_ENABLED') != 'true')


def enabled(name):
    return os.getenv(name) == "true"


def gemini_status(value):
    row = record(value)
    if (set(row) != {"state", "revision", "model_id", "updated_at", "verified_until", "inference_enabled"}
            or row["state"] not in {"disconnected", "pending_verification", "credential_verified", "verification_expired"}
            or type(row["revision"]) is not int or not 0 <= row["revision"] <= 2147483647
            or row["inference_enabled"] is not False
            or (row["model_id"] is not None and (not isinstance(row["model_id"], str) or not re.fullmatch(r"models/[a-zA-Z0-9._-]{1,193}", row["model_id"])))):
        bad_core()
    return row


def install_ai_routes(app, auth, invoke, visible, *, render, form, hidden, csrf_value, read_form, redirect, invoke_local_stream=None, storage_transport=None):
    streams = RunStreams()

    async def access(request, workspace_id, *, admin=False):
        session = await auth.current(request)
        row = (await visible(session)).get(workspace_id)
        if row is None:
            raise HTTPException(404, "Workspace not found")
        if admin and row["role"] not in ("owner", "admin"):
            raise HTTPException(403, "Workspace administrator required")
        return session, row

    def workspace_path(workspace_id, suffix):
        return f"/app/workspaces/{workspace_id}/{suffix}"

    def importer(workspace,field="prompt"):
        if field == "data_csv":
            office = knowledge_available()
            return ('<details data-import-document="data_csv" data-endpoint="'+workspace_path(workspace,"knowledge/office_preview")+'">'
                    '<summary>Import a table</summary><p>UTF-8 CSV up to 16 KiB stays in the browser until submission. '
                    + ('Preview sends the entire XLSX file (up to 32 KiB) to the private parser. Use a flat first visible sheet with headers, no hidden rows or columns, merged cells or formulas. Dates may appear as stored numbers.' if office else 'Workbook preview is unavailable.')
                    + '</p><label>Table file<input type="file" accept="'+('.csv,.xlsx' if office else '.csv')+'"></label>'
                    '<button disabled type="button">Preview table</button><output role="status"></output>'
                    '<label>Editable CSV preview<textarea maxlength="16384" rows="6"></textarea></label>'
                    '<button data-insert disabled type="button">Use reviewed CSV</button></details>')
        if not knowledge_available():
            return ""
        return ('<details data-import-document="'+field+'" data-endpoint="'+workspace_path(workspace,"knowledge/office_preview")+'">'
                '<summary>Import a file as text</summary><p>Up to 32 KiB. UTF-8 text, Markdown, JSON and CSV stay in the browser for preview. '
                'Office files, PDFs and PNGs go to the configured private parser. PDF and image recognition require operator activation.</p>'
                '<label>Source file<input type="file" accept=".txt,.md,.csv,.json,.docx,.odt,.ods,.odp,.xlsx,.pptx,.pdf,.png"></label>'
                '<label><input type="checkbox" data-pictures>Include English OCR for up to three embedded DOCX, ODT or PPTX PNGs. Full images may contain hidden text.</label>'
                '<button disabled type="button">Preview text</button><output role="status"></output>'
                '<label>Editable preview<textarea maxlength="32768" rows="6"></textarea></label>'
                '<button data-insert disabled type="button">Use reviewed text</button></details>')

    def ui(request, title, content, *, row=None):
        if row is not None:
            content = '<p>Workspace: ' + e(row["workspaces"]["name"]) + '</p>' + content
        return render(title, content, csrf=csrf_value(request), private=True)

    def offline_notice(request, title, row):
        content = '<p role="status">Synthetic execution is disabled in this environment. Hosted inference is not enabled.</p>' + link('/app/ai-settings', 'Gemini connection settings')
        if title in ('Chat', 'Agent Studio') and enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            content += '<p>Explicit local inference is available. It is not a hosted-model fallback.</p>'
            content += link('/app/local-ai', 'Open Local AI and local agent team')
            if durable_local_available():
                content += '<p>'+link(workspace_path(row['workspace_id'],'local-runs'),'Open saved local chat and agent team runs')+'</p>'
        if title == 'Chat' and enabled('THINKFRAME_GEMINI_CHAT_ENABLED') and enabled('PYTHON_GEMINI_BYOK_ENABLED'):
            content += '<p>'+link('/app/gemini-chat','Open explicitly authorized Gemini chat')+'</p>'
        return ui(request, title, content, row=row)

    def require_offline():
        if not offline_available():
            raise HTTPException(404, "Synthetic execution is disabled")

    def action(request, path, inputs, label):
        return form(path, csrf_value(request), inputs, label)

    async def command(session, endpoint, workspace, operation, **body):
        result = record(await invoke(session, "POST", endpoint, {"workspace_id": workspace, "operation": operation, **body}))
        if result.get("operation") != operation or "data" not in result:
            bad_core()
        return result["data"]

    async def run_data(session, workspace, run_id):
        result = bound(await invoke(session, "GET", query(f"/v1/offline/runs/{run_id}", workspace_id=workspace)), workspace, run_id)
        if result.get("kind") not in ("chat_response", "comparison") or result.get("state") not in STATES:
            bad_core()
        return result

    def run_links(workspace, values):
        result = []
        for value in rows(values, 50):
            row = bound(value, workspace)
            result.append(link(workspace_path(workspace, 'runs/' + row['id']), row.get('state', 'Run')) + ' · ' + e(str(row.get('prompt', ''))[:100]))
        return listing(result)

    @app.get('/app/workspaces/{workspace_id}/chat')
    async def chat(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if not offline_available():
            content=""
            if row["role"]!="viewer":
                if enabled("THINKFRAME_LOCAL_INFERENCE_ENABLED"):
                    content+=live_chat(request,workspace_id,session)
                    content+=link(workspace_path(workspace_id,"local-ai"),"Local context and team options")
                content+="<h2>Provider chat</h2>"+await model_picker(request,session,workspace_id,False)
            else:
                content+="<p>Workspace execution requires a contributing role.</p>"
            if gemini_chat_enabled():
                content+=link(workspace_path(workspace_id,"gemini-chat"),"Gemini chat and history")
            return ui(request,"Chat",content,row=row)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'chat')
        threads = rows(await invoke(session, 'GET', query('/v1/offline/threads', workspace_id=workspace), array=True))
        content = '<p>Disposable synthetic conversations only.</p>' + action(request, path + '/new', hidden('id', str(uuid4())) + input_box('Conversation title', 'title'), 'Create conversation')
        content += listing([link(path + '/' + bound(thread, workspace)['id'], thread.get('title', 'Conversation')) for thread in threads])
        return ui(request, 'Chat', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/chat/new')
    async def new_thread(request: Request, workspace_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'title')
        session, _ = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), uid(values['id'])
        result = await invoke(session, 'POST', '/v1/offline/threads', {'workspace_id': workspace, 'id': identifier, 'title': text(values['title'], 120)})
        bound(result, workspace, identifier)
        return redirect(workspace_path(workspace, 'chat/' + identifier))

    @app.get('/app/workspaces/{workspace_id}/chat/{thread_id}')
    async def thread(request: Request, workspace_id: UUID, thread_id: UUID):
        require_offline()
        session, row = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(thread_id)
        threads = rows(await invoke(session, 'GET', query('/v1/offline/threads', workspace_id=workspace), array=True))
        selected = next((item for item in threads if bound(item, workspace)['id'] == identifier), None)
        if selected is None:
            raise HTTPException(404, 'Conversation not found')
        runs = rows(await invoke(session, 'GET', query('/v1/offline/runs', workspace_id=workspace, thread_id=identifier), array=True), 50)
        if any(item.get('thread_id') != identifier or item.get('kind') != 'chat_response' for item in runs):
            bad_core()
        path = workspace_path(workspace, 'chat/' + identifier)
        inputs = hidden('id', str(uuid4())) + select('Synthetic model', 'model', MODELS) + area('Message', 'prompt', 4000)
        return ui(request, str(selected.get('title', 'Conversation')), '<p>Synthetic execution only.</p>' + run_links(workspace, runs) + action(request, path, inputs, 'Send message') + link(workspace_path(workspace, 'chat'), 'Back to conversations'), row=row)

    @app.post('/app/workspaces/{workspace_id}/chat/{thread_id}')
    async def chat_submit(request: Request, workspace_id: UUID, thread_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'model', 'prompt')
        session, _ = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), uid(values['id'])
        payload = {'workspace_id': workspace, 'id': identifier, 'thread_id': str(thread_id), 'prompt': text(values['prompt'], 4000), 'models': [choice(values['model'], MODELS)]}
        result = bound(await invoke(session, 'POST', '/v1/offline/runs', payload), workspace, identifier)
        if result.get('thread_id') != str(thread_id) or result.get('kind') != 'chat_response':
            bad_core()
        return redirect(workspace_path(workspace, 'runs/' + identifier))

    @app.get('/app/workspaces/{workspace_id}/compare')
    async def compare(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if not offline_available():
            content=(await model_picker(request,session,workspace_id,True) if row["role"]!="viewer"
                     else "<p>Workspace execution requires a contributing role.</p>")
            if gemini_chat_enabled():
                content+=link(workspace_path(workspace_id,"gemini-compare"),"Gemini comparison and history")
            return ui(request,"Compare",content,row=row)
        workspace = str(workspace_id)
        runs = rows(await invoke(session, 'GET', query('/v1/offline/runs', workspace_id=workspace), array=True), 50)
        content = '<p>Compare synthetic models only; no hosted inference.</p>' + action(request, workspace_path(workspace, 'compare'), hidden('id', str(uuid4())) + select('First model', 'first', MODELS, MODELS[0]) + select('Second model', 'second', MODELS, MODELS[1]) + select('Third model (optional)', 'third', ('none', *MODELS)) + area('Prompt', 'prompt', 4000), 'Compare models')
        return ui(request, 'Compare', content + run_links(workspace, [item for item in runs if item.get('kind') == 'comparison']), row=row)

    @app.post('/app/workspaces/{workspace_id}/compare')
    async def compare_submit(request: Request, workspace_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'first', 'second', 'third', 'prompt')
        session, _ = await access(request, workspace_id)
        models = [choice(values[key], MODELS) for key in ('first', 'second')]
        if values['third'] != 'none':
            models.append(choice(values['third'], MODELS))
        if len(models) != len(set(models)):
            invalid()
        workspace, identifier = str(workspace_id), uid(values['id'])
        result = bound(await invoke(session, 'POST', '/v1/offline/runs', {'workspace_id': workspace, 'id': identifier, 'prompt': text(values['prompt'], 4000), 'models': models}), workspace, identifier)
        if result.get('kind') != 'comparison' or result.get('thread_id') is not None:
            bad_core()
        return redirect(workspace_path(workspace, 'runs/' + identifier))

    @app.get('/app/workspaces/{workspace_id}/runs/{run_id}')
    async def offline_run(request: Request, workspace_id: UUID, run_id: UUID):
        require_offline()
        session, row = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(run_id)
        run = await run_data(session, workspace, identifier)
        path = workspace_path(workspace, 'runs/' + identifier)
        content = '<p role="status">State: ' + e(run['state']) + '</p><h2>Prompt</h2><pre>' + e(run.get('prompt', '')) + '</pre>'
        if run.get('deltas'):
            content += '<h2>Partial response</h2><pre>' + e(''.join(str(delta.get('text', '')) for delta in rows(run['deltas'], 128))) + '</pre>'
        if run.get('result') is not None:
            for lane in rows(record(run['result']).get('lanes'), 3):
                content += '<h2>' + e(lane.get('model_id')) + '</h2><pre>' + e(lane.get('text') or lane.get('error_code') or '') + '</pre>'
                if lane.get('usage'):
                    usage = record(lane['usage'])
                    content += '<p>Synthetic units: ' + e(usage.get('total_units')) + ' (not billed)</p>'
        if run.get('error_code'):
            content += '<p role="alert">' + e(run['error_code']) + '</p>'
        if run['state'] not in TERMINAL:
            content += panel(path)
            content += '<p>' + link(path, 'Refresh durable result') + '</p>' + action(request, path + '/cancel', confirm('Cancel this run'), 'Cancel run')
            if run['kind'] == 'comparison':
                for model in run.get('models', []):
                    if model in MODELS and model not in run.get('cancelled_models', []):
                        content += action(request, path + '/cancel', hidden('model', model) + confirm('Cancel ' + model), 'Cancel model')
        if run['kind'] == 'chat_response':
            thread_id = uid(run.get('thread_id'), upstream=True)
            content += '<p>' + link(workspace_path(workspace, 'chat/' + thread_id), 'Back to conversation') + '</p>'
            if run['state'] in TERMINAL:
                content += action(request, path + '/regenerate', hidden('id', str(uuid4())) + select('Synthetic model', 'model', MODELS, run.get('models', [None])[0]), 'Regenerate response')
        else:
            content += link(workspace_path(workspace, 'compare'), 'Back to comparisons')
        return ui(request, 'Run details', content, row=row)

    @app.get('/app/workspaces/{workspace_id}/runs/{run_id}/events')
    async def offline_events(request: Request, workspace_id: UUID, run_id: UUID):
        async def load():
            require_offline()
            session, _ = await access(request, workspace_id)
            return await run_data(session, str(workspace_id), str(run_id))

        return await streams.response(request, load)

    @app.get('/app/workspaces/{workspace_id}/agent-runs/{run_id}/events')
    async def agent_events(request: Request, workspace_id: UUID, run_id: UUID):
        async def load():
            require_offline()
            session, _ = await access(request, workspace_id)
            return bound(await command(session, '/v1/agents', str(workspace_id), 'read', id=str(run_id)), str(workspace_id), str(run_id))

        return await streams.response(request, load, agent=True)

    @app.post('/app/workspaces/{workspace_id}/runs/{run_id}/cancel')
    async def cancel_run(request: Request, workspace_id: UUID, run_id: UUID):
        require_offline()
        values = await read_form(request)
        if set(values) not in ({'confirm'}, {'confirm', 'model'}) or values['confirm'] != 'yes':
            invalid()
        session, _ = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(run_id)
        run = await run_data(session, workspace, identifier)
        payload = {'workspace_id': workspace}
        if 'model' in values:
            model = choice(values['model'], MODELS)
            if run['kind'] != 'comparison' or model not in run.get('models', []):
                invalid()
            payload['model'] = model
        result = record(await invoke(session, 'POST', f'/v1/offline/runs/{identifier}/cancel', payload))
        if result.get('status') not in {'CANCEL_REQUESTED', 'CANCELLED', 'SUCCEEDED', 'FAILED', 'RECONCILIATION_REQUIRED'}:
            bad_core()
        return redirect(workspace_path(workspace, 'runs/' + identifier))

    @app.post('/app/workspaces/{workspace_id}/runs/{run_id}/regenerate')
    async def regenerate(request: Request, workspace_id: UUID, run_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'model')
        session, _ = await access(request, workspace_id)
        workspace, original = str(workspace_id), str(run_id)
        run = await run_data(session, workspace, original)
        if run['kind'] != 'chat_response' or run['state'] not in TERMINAL:
            invalid()
        identifier = uid(values['id'])
        payload = {'workspace_id': workspace, 'id': identifier, 'thread_id': uid(run.get('thread_id'), upstream=True), 'prompt': text(run.get('prompt'), 4000), 'models': [choice(values['model'], MODELS)], 'regenerate_id': original}
        result = bound(await invoke(session, 'POST', '/v1/offline/runs', payload), workspace, identifier)
        if result.get('regenerate_id') != original or result.get('thread_id') != payload['thread_id']:
            bad_core()
        return redirect(workspace_path(workspace, 'runs/' + identifier))

    def agent_fields(agent):
        return (hidden('id', agent.get('id', str(uuid4()))) + hidden('version', str(agent.get('version', 0)))
                + input_box('Agent title', 'title', agent.get('title', '')) + area('Instructions', 'instructions', 2000, agent.get('instructions', ''))
                + select('Synthetic model', 'model', MODELS, agent.get('model'))
                + input_box('Step limit', 'steps', agent.get('step_limit', 3), kind='number', min_value=1, max_value=25)
                + input_box('Unit limit', 'units', agent.get('unit_limit', 8192), kind='number', min_value=1024, max_value=65536)
                + input_box('Timeout seconds', 'seconds', agent.get('timeout_seconds', 60), kind='number', min_value=10, max_value=120))

    @app.get('/app/workspaces/{workspace_id}/agents')
    async def agents(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if not offline_available():
            if gemini_chat_enabled():
                return redirect(workspace_path(workspace_id, 'gemini-agents'))
            if row['role'] != 'viewer':
                return redirect(workspace_path(workspace_id, 'library/agent'))
            return offline_notice(request, 'Agent Studio', row)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'agents')
        definitions = rows(await command(session, '/v1/agents', workspace, 'agents'), 50)
        content = '<p>Bounded synthetic agents only.</p>' + action(request, path + '/save', agent_fields({}), 'Create agent')
        content += listing([link(path + '/' + bound(agent, workspace)['id'], agent.get('title', 'Agent')) for agent in definitions])
        return ui(request, 'Agent Studio', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/agents/save')
    async def save_agent(request: Request, workspace_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'version', 'title', 'instructions', 'model', 'steps', 'units', 'seconds')
        session, _ = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), uid(values['id'])
        version = integer(values['version'], 0, 19)
        result = bound(await command(session, '/v1/agents', workspace, 'save', id=identifier, expected_version=version,
                      title=text(values['title'], 120), instructions=text(values['instructions'], 2000), model=choice(values['model'], MODELS),
                      step_limit=integer(values['steps'], 1, 25), unit_limit=integer(values['units'], 1024, 65536), timeout_seconds=integer(values['seconds'], 10, 120)), workspace, identifier)
        if result.get('version') != version + 1:
            bad_core()
        return redirect(workspace_path(workspace, 'agents/' + identifier))

    @app.get('/app/workspaces/{workspace_id}/agents/{agent_id}')
    async def agent(request: Request, workspace_id: UUID, agent_id: UUID):
        require_offline()
        session, row = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(agent_id)
        definitions = rows(await command(session, '/v1/agents', workspace, 'agents'), 50)
        selected = next((item for item in definitions if bound(item, workspace)['id'] == identifier), None)
        if selected is None:
            raise HTTPException(404, 'Agent not found')
        path = workspace_path(workspace, 'agents')
        runs = rows(await command(session, '/v1/agents', workspace, 'runs', agent_id=identifier), 20)
        if any(item.get('agent_id') != identifier for item in runs):
            bad_core()
        content = '<p>Version ' + e(selected.get('version')) + '</p>'
        if type(selected.get('version')) is int and 1 <= selected['version'] < 20:
            content += action(request, path + '/save', agent_fields(selected), 'Save new version')
        inputs = hidden('id', str(uuid4())) + hidden('version', str(selected.get('version'))) + area('Task prompt', 'prompt', 4000)
        content += action(request, path + '/' + identifier + '/run', inputs, 'Run synthetic agent')
        content += listing([link(workspace_path(workspace, 'agent-runs/' + bound(run, workspace)['id']), run.get('state', 'Run')) for run in runs])
        return ui(request, str(selected.get('title', 'Agent')), content, row=row)

    @app.post('/app/workspaces/{workspace_id}/agents/{agent_id}/run')
    async def agent_submit(request: Request, workspace_id: UUID, agent_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'id', 'version', 'prompt')
        session, _ = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), uid(values['id'])
        result = bound(await command(session, '/v1/agents', workspace, 'submit', id=identifier, agent_id=str(agent_id), agent_version=integer(values['version'], 1, 20), prompt=text(values['prompt'], 4000)), workspace, identifier)
        if result.get('agent_id') != str(agent_id):
            bad_core()
        return redirect(workspace_path(workspace, 'agent-runs/' + identifier))

    @app.get('/app/workspaces/{workspace_id}/agent-runs/{run_id}')
    async def agent_run(request: Request, workspace_id: UUID, run_id: UUID):
        require_offline()
        session, row = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(run_id)
        run = bound(await command(session, '/v1/agents', workspace, 'read', id=identifier), workspace, identifier)
        if run.get('state') not in STATES:
            bad_core()
        content = '<p role="status">State: ' + e(run['state']) + '</p><h2>Task</h2><pre>' + e(run.get('prompt', '')) + '</pre>'
        for step in rows(run.get('steps'), 3):
            content += '<h2>' + e(step.get('action')) + '</h2><pre>' + e(step.get('text', '')) + '</pre>'
        if run.get('result'):
            result = record(run['result'])
            content += '<h2>Result</h2><pre>' + e(result.get('text', '')) + '</pre><p>Synthetic units: ' + e(result.get('total_units')) + '</p>'
        if run.get('error_code'):
            content += '<p role="alert">' + e(run['error_code']) + '</p>'
        path = workspace_path(workspace, 'agent-runs/' + identifier)
        if run['state'] not in TERMINAL:
            content += panel(path)
            content += link(path, 'Refresh durable result') + action(request, path + '/cancel', confirm('Cancel this agent run'), 'Cancel run')
        content += '<p>' + link(workspace_path(workspace, 'agents/' + uid(run.get('agent_id'), upstream=True)), 'Back to agent') + '</p>'
        return ui(request, 'Agent run', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/agent-runs/{run_id}/cancel')
    async def cancel_agent(request: Request, workspace_id: UUID, run_id: UUID):
        require_offline()
        values = await read_form(request)
        exact(values, 'confirm')
        if values['confirm'] != 'yes':
            invalid()
        session, _ = await access(request, workspace_id)
        result = record(await command(session, '/v1/agents', str(workspace_id), 'cancel', id=str(run_id)))
        if result.get('status') not in {'CANCEL_REQUESTED', 'CANCELLED', 'SUCCEEDED', 'FAILED', 'RECONCILIATION_REQUIRED'}:
            bad_core()
        return redirect(workspace_path(workspace_id, 'agent-runs/' + str(run_id)))

    @app.get('/app/workspaces/{workspace_id}/knowledge')
    async def knowledge(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if not knowledge_available():
            return ui(request, 'Knowledge and memory', '<p>New ingestion is disabled. Current source lifecycle and citation reads remain governed by backend membership and retention policy.</p>'+
                link(workspace_path(workspace_id,'knowledge/lifecycle'),'Read retained source lifecycle and exact citations'),row=row)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'knowledge')
        documents = rows(await command(session, '/v1/knowledge', workspace, 'documents'))
        ingests = rows(await command(session, '/v1/knowledge', workspace, 'ingests'))
        memories = rows(await command(session, '/v1/knowledge', workspace, 'memories'))
        filing = rows(await command(session, '/v1/knowledge', workspace, 'filing')) if documents else []
        folders = {uid(item.get('document_id'),upstream=True):item['collection'] for item in filing}
        if len(folders)!=len(filing):
            bad_core()
        content = link(path+'/lifecycle','Review retained source lifecycle and exact citations')+ ('<p>Disposable synthetic storage and search only. Do not submit sensitive data to a test environment.</p>' if offline_available() else '<p>Semantic vectors are generated by the configured local model. Workspace visibility and retention policies apply.</p>') + '<h2>Import a document</h2>'
        content += action(request, path + '/ingest', hidden('id', str(uuid4())) + input_box('Title', 'title', limit=160) + select('Visibility', 'visibility', ('private', 'workspace')) + select('Media type', 'media_type', ('text/plain', 'text/markdown', 'text/csv', 'application/json')) + importer(workspace,'content') + area('Document content', 'content', 32768), 'Queue document')
        content += '<h2>Documents</h2><p>Collection names are personal. Clear a name to unfile a document.</p>'
        for doc in documents:
            key=uid(doc.get('id'),upstream=True)
            content+='<article><h3>'+e(doc['title'])+'</h3><p>'+e(doc['visibility'])+' · Expires '+e(doc['expires_at'])+'</p>'
            content+=action(request,path+'/file',hidden('document_id',key)+
                '<label>Collection<input name="collection" maxlength="80" value="'+e(folders.get(key,''))+'"></label>','Update collection')
            content+=link(query(path+'/lifecycle',source_kind='document',source_id=key),'Review source retention or deletion')+'</article>'
        if not documents:
            content+='<p>No visible documents.</p>'
        if not offline_available():
            if row['role'] != 'viewer':
                content += action(request, path + '/consolidate', hidden('actor', str(session.user_id)),
                                  'Review duplicates and local indexes')
            content += '<h2>Reindex existing document</h2><p>Re-embed your own unexpired document using the configured local model.</p>'
            rebuild_id = str(uuid4())
            content += '<p>Rebuild request ' + e(rebuild_id) + '. If the reply is lost, check ingestion jobs before starting another request.</p>'
            content += action(request, path + '/reindex', hidden('id', rebuild_id) + input_box('Document ID', 'document_id', limit=36), 'Queue reindex')
            content += listing([e(doc.get('title')) + ' · ' + e(uid(doc.get('id'), upstream=True)) for doc in documents])
        content += '<h2>Ingestion jobs</h2>' + listing([e(uid(job.get('document_id'), upstream=True)) + ' · ' + e(job.get('state')) + ' · request ' + e(uid(job.get('id'), upstream=True)) for job in ingests])
        content += '<h2>Search</h2>' + action(request, path + '/search', input_box('Search query', 'query', limit=256) + select('Search method', 'method', ('text', 'vector', 'hybrid'))
            +'<label>Optional personal collection<input name="collection" maxlength="80" list="my-collections"></label>'
            +'<datalist id="my-collections">'+''.join('<option value="'+e(name)+'"></option>' for name in sorted(set(folders.values())))+'</datalist>', 'Search knowledge')
        content += '<h2>Remember preference</h2>' + action(request, path + '/remember', area('Preference', 'content', 1024) + select('Visibility', 'visibility', ('private', 'workspace')) + input_box('Retention days', 'days', 7, kind='number', min_value=1, max_value=90), 'Save memory')
        content += '<h2>Memories</h2>' + listing([e(memory.get('content')) + ' · ' + e(memory.get('visibility')) + link(query(path+'/lifecycle',source_kind='memory',source_id=uid(memory.get('id'),upstream=True)),'Review memory retention or deletion') for memory in memories])
        if enabled('THINKFRAME_APPROVALS_ENABLED') and row['workspaces']['kind']=='organization':
            content += '<p>'+link(workspace_path(workspace,'approvals'),'Review or request private document sharing')+'</p>'
        return ui(request, 'Knowledge and memory', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/knowledge/{operation}')
    async def knowledge_action(request: Request, workspace_id: UUID, operation: str):
        if not knowledge_available():
            raise HTTPException(404, 'Knowledge is disabled')
        if operation not in ('consolidate','invalidate_index','office_preview','file','ingest', 'reindex', 'search', 'remember', 'forget_document', 'forget_memory'):
            invalid()
        values = await read_form(request, max_bytes=140 * 1024 if operation in ('ingest','office_preview') else 16 * 1024)
        session, row = await access(request, workspace_id)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'knowledge')
        if operation in ('consolidate', 'invalidate_index'):
            if offline_available():
                invalid()
            if row['role'] == 'viewer' or values.pop('actor', None) != str(session.user_id):
                raise HTTPException(403, 'Workspace or account changed')
            fields = {}
            if operation == 'invalidate_index':
                exact(values, 'document_id', 'revision', 'publication_id', 'confirm')
                if values['confirm'] != 'yes' or not re.fullmatch('[a-f0-9]{64}', values['revision']):
                    invalid()
                fields = dict(document_id=uid(values['document_id']), revision=values['revision'],
                              publication_id=uid(values['publication_id']), confirm=True)
            else:
                exact(values)
            payload = await command(session, '/v1/knowledge', workspace, operation, **fields)
            try:
                result = (IndexReceipt if fields else IndexReview).model_validate(payload)
            except ValueError:
                bad_core()
            if str(result.actor_id) != str(session.user_id) or result.workspace_id != workspace_id:
                bad_core()
            if fields:
                if (str(result.document_id), result.revision, str(result.publication_id)) != (
                    fields['document_id'], fields['revision'], fields['publication_id']
                ):
                    bad_core()
                return ui(request, 'Index change confirmed',
                          '<p>The reviewed index was cleared. A later rebuild is unaffected.</p>' +
                          link(path, 'Back to knowledge'), row=row)
            content = '<p>Exact copies and similar documents at 85% or higher. No sources were changed.</p>'
            titles = {doc.id: doc.title for doc in result.documents}
            for pair in result.matches:
                content += '<article><h3>' + e(pair.kind.title()) + ' · ' + (
                    'Exact copy' if pair.method == 'exact' else f'{pair.similarity:.1%} similarity') + '</h3>'
                for key in (pair.left_id, pair.right_id):
                    content += '<p>' + link(query(path + '/lifecycle', source_kind=pair.kind, source_id=str(key)),
                                            titles.get(key, 'Memory') + ' · ' + str(key)) + '</p>'
                content += '</article>'
            if not result.matches:
                content += '<p>No matches found in this review.</p>'
            if result.truncated:
                content += '<p>Only a subset of sources or matches is shown.</p>'
            content += '<h2>Local search indexes</h2><p>Clearing an index keeps the document and keyword search. Rebuild it to restore semantic search.</p>'
            for doc in result.documents:
                if doc.publication_id:
                    content += '<article><h3>' + e(doc.title) + '</h3><p>' + str(doc.id) + '</p>'
                    content += action(request, path + '/invalidate_index',
                        hidden('actor', str(result.actor_id)) + hidden('document_id', str(doc.id)) +
                        hidden('revision', doc.revision) + hidden('publication_id', str(doc.publication_id)) +
                        confirm('Clear this local index only'), 'Clear index') + '</article>'
            return ui(request, 'Review duplicates and indexes', content + link(path, 'Back to knowledge'), row=row)
        if operation=='office_preview':
            pictures=choice(values.pop('pictures','no'),('yes','no'))
            exact(values,'kind','content')
            preview=await command(session,'/v1/knowledge',workspace,operation,
                kind=choice(values['kind'],('pdf','png','odt','docx','pptx','xlsx','xlsx_csv','ods','odp')),
                include_images=pictures=='yes',content=text(values['content'],43692))
            if not isinstance(preview,str) or not 1<=len(preview.encode())<=32768:
                bad_core()
            return JSONResponse({'text':preview},headers={'Cache-Control':'no-store'})
        if operation=='file':
            exact(values,'document_id','collection')
            if await command(session,'/v1/knowledge',workspace,operation,
                document_id=uid(values['document_id']),collection=values['collection'].strip() or None) is not True:
                raise HTTPException(409,'Collection unchanged. Reload the document list.')
        elif operation == 'ingest':
            exact(values, 'id', 'title', 'visibility', 'media_type', 'content')
            data = record(await command(session, '/v1/knowledge', workspace, operation, id=uid(values['id']), title=text(values['title'], 160), visibility=choice(values['visibility'], ('private', 'workspace')), media_type=choice(values['media_type'], ('text/plain', 'text/markdown', 'text/csv', 'application/json')), content=text(values['content'], 32768)))
            uid(data.get('document_id'), upstream=True)
            if data.get('id') != values['id'] or data.get('state') not in STATES:
                bad_core()
        elif operation == 'reindex':
            if offline_available():
                invalid()
            exact(values, 'id', 'document_id')
            identifier, document_id = uid(values['id']), uid(values['document_id'])
            data = record(await command(session, '/v1/knowledge', workspace, operation, id=identifier, document_id=document_id))
            if data.get('id') != identifier or data.get('document_id') != document_id or data.get('state') not in STATES:
                bad_core()
        elif operation == 'search':
            collection=values.pop('collection','').strip() or None
            exact(values, 'query', 'method')
            results = rows(await command(session, '/v1/knowledge', workspace, operation, collection=collection,query=text(values['query'], 256), method=choice(values['method'], ('text', 'vector', 'hybrid'))), 20)
            content = listing(['<pre>' + e(result.get('content')) + '</pre><p>Document: ' + e(result.get('document_id')) + ' · Revision: ' + e(result.get('revision')) + ' · Chunk: ' + e(result.get('ordinal')) + '</p>' for result in results])
            return ui(request, 'Knowledge search results', content + link(path, 'Back to knowledge'), row=row)
        elif operation == 'remember':
            exact(values, 'content', 'visibility', 'days')
            uid(await command(session, '/v1/knowledge', workspace, operation, content=text(values['content'], 1024), visibility=choice(values['visibility'], ('private', 'workspace')), retention_days=integer(values['days'], 1, 90)), upstream=True)
        elif operation in ('forget_document', 'forget_memory'):
            exact(values, 'id', 'confirm')
            if values['confirm'] != 'yes':
                invalid()
            if await command(session, '/v1/knowledge', workspace, operation, id=uid(values['id'])) is not True:
                raise HTTPException(409, 'Record was not removed. Reload before retrying.')
        return redirect(path)

    @app.get('/app/workspaces/{workspace_id}/ai-settings')
    async def gemini(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        status = gemini_status(await invoke(session, 'GET', f'/v1/workspaces/{workspace_id}/gemini-connection'))
        content = '<p>One configured Gemini model. Inference remains disabled until independently verified free eligibility and runtime acceptance.</p><p>Connection: ' + e(status['state'].replace('_', ' ')) + '</p><p>Model: ' + e(status['model_id'] or 'Not configured') + '</p>'
        path = workspace_path(workspace_id, 'ai-settings')
        if row['role'] != 'viewer':
            revision = hidden('actor', str(session.user_id))+hidden('revision', str(status['revision']))
            if enabled('PYTHON_GEMINI_BYOK_ENABLED'):
                content += action(request, path + '/save', revision + '<label>Your Gemini API key<input type="password" name="api_key" autocomplete="off" minlength="16" maxlength="4096" required></label>', 'Save or replace key')
                if status['state'] != 'disconnected':
                    content += action(request, path + '/verify', revision + confirm('Verify model-list access with this key; this does not authorize inference'), 'Verify credential')
            if status['state'] != 'disconnected':
                content += action(request, path + '/disconnect', revision + confirm('Disconnect this Gemini key'), 'Disconnect key')
        return ui(request, 'Gemini connection', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/ai-settings/{operation}')
    async def gemini_mutation(request: Request, workspace_id: UUID, operation: str):
        if operation != 'disconnect' and not enabled('PYTHON_GEMINI_BYOK_ENABLED'):
            raise HTTPException(404, 'Credential management disabled')
        values = await read_form(request)
        session, row = await access(request, workspace_id)
        if row['role'] == 'viewer' or values.get('actor') != str(session.user_id):
            raise HTTPException(403, 'The reviewed active account is required')
        revision = integer(values.get('revision', ''), 0, 2147483647)
        payload = {'revision': revision}
        if operation == 'save':
            exact(values, 'actor', 'revision', 'api_key')
            key = values['api_key']
            if not re.fullmatch(r'[!-~]{16,4096}', key):
                invalid()
            payload['api_key'] = key
            method = 'PUT'
        elif operation == 'disconnect':
            exact(values, 'actor', 'revision', 'confirm')
            if values['confirm'] != 'yes':
                invalid()
            method = 'DELETE'
        elif operation == 'verify':
            exact(values, 'actor', 'revision', 'confirm')
            if values['confirm'] != 'yes':
                invalid()
            method = 'POST'
        else:
            invalid()
        status = gemini_status(await invoke(session, method, f'/v1/workspaces/{workspace_id}/gemini-connection', payload))
        if operation == 'save' and (status['revision'] != revision + 1 or status['state'] != 'pending_verification'):
            bad_core()
        if operation == 'disconnect' and status['state'] != 'disconnected':
            bad_core()
        if operation == 'verify' and (status['revision'] != revision or status['state'] != 'credential_verified'):
            bad_core()
        return redirect(workspace_path(workspace_id, 'ai-settings'))

    def catalog_enabled():
        return not enabled('PYTHON_GEMINI_BYOK_ENABLED') and enabled('PYTHON_MODEL_HUB_ENABLED')

    def model_identifier(value):
        if not isinstance(value, str) or not re.fullmatch(r'[A-Za-z0-9._:/-]{1,200}', value) or '://' in value:
            invalid()
        return value

    @app.get('/app/models')
    async def models(request: Request):
        session = await auth.current(request)
        memberships=await visible(session)
        discovery="<h2>Workspace models</h2>"+listing([
            e(row["workspaces"]["name"])+" · "+link(workspace_path(workspace,"chat"),"Discover and chat")
            +" · "+link(workspace_path(workspace,"compare"),"Compare") for workspace,row in memberships.items()
        ]) if memberships else link("/app/workspaces","Select a workspace")
        if not catalog_enabled():
            return ui(request,"Models",discovery)
        values = dict(request.query_params)
        if len(values) != len(request.query_params.multi_items()) or set(values) - {'provider', 'search', 'offset', 'candidates_only', 'input_modality', 'output_modality'}:
            invalid()
        provider = choice(values.get('provider', 'gemini'), PROVIDERS)
        search = values.get('search', '')
        if len(search) > 160:
            invalid()
        offset = integer(values.get('offset', '0'), 0, 2000)
        candidates = choice(values.get('candidates_only', 'true'), ('true', 'false'))
        params = {'provider': provider, 'search': search, 'offset': offset, 'limit': 25, 'candidates_only': candidates}
        for key in ('input_modality', 'output_modality'):
            if values.get(key) not in ('any', None):
                params[key] = choice(values[key], MODALITIES)
        result = record(await invoke(session, 'GET', query('/v1/models', **params)))
        if result.get('provider') != provider or result.get('offset') != offset or result.get('limit') != 25 or result.get('inferenceEnabled') is not False:
            bad_core()
        # Search controls submit GET only. No secret values or inference paths.
        controls = select('Provider', 'provider', PROVIDERS, provider) + '<label>Search models<input name="search" maxlength="160" value="' + e(search) + '"></label>' + select('Free candidates only', 'candidates_only', ('true', 'false'), candidates)
        controls += select('Input capability', 'input_modality', ('any', *MODALITIES), values.get('input_modality', 'any')) + select('Output capability', 'output_modality', ('any', *MODALITIES), values.get('output_modality', 'any'))
        content = discovery+'<p>Legacy read-only catalog. Zero price is not verification; inference is disabled.</p><form class="web-form" method="get" action="/app/models">' + controls + '<button class="button primary">Search catalog</button></form>'
        entries = []
        for item in rows(result.get('models'), 25):
            if item.get('providerId') != provider:
                bad_core()
            identifier = model_identifier(item.get('providerModelId'))
            entries.append(link(query('/app/models/detail', provider=provider, model_id=identifier), item.get('displayName', identifier)) + ' · ' + e(item.get('accessClass', 'unknown')) + ' · Execution disabled')
        content += listing(entries)
        pagination = {key: value for key, value in params.items() if key not in ('limit', 'offset')}
        if offset:
            content += link(query('/app/models', **pagination, offset=max(0, offset-25)), 'Previous') + ' '
        if type(result.get('nextOffset')) is int and offset < result['nextOffset'] <= 2000:
            content += link(query('/app/models', **pagination, offset=result['nextOffset']), 'Next')
        if enabled('PYTHON_MODEL_HUB_PREFERENCES_ENABLED'):
            prefs = record(await invoke(session, 'GET', '/v1/models/preferences'))
            for key, label, maximum in (('favorites', 'Favorites', 100), ('recent', 'Recent', 50)):
                content += '<h2>' + label + '</h2>' + listing([link(query('/app/models/detail', provider=choice(item.get('providerId'), PROVIDERS), model_id=model_identifier(item.get('modelId'))), item.get('modelId')) for item in rows(prefs.get(key), maximum)])
        return ui(request, 'Model Hub', content)

    @app.get('/app/models/detail')
    async def model_detail(request: Request, provider: str, model_id: str):
        if not catalog_enabled():
            raise HTTPException(404, 'Catalog disabled')
        session = await auth.current(request)
        provider, model_id = choice(provider, PROVIDERS), model_identifier(model_id)
        result = record(await invoke(session, 'GET', query('/v1/models/detail', provider=provider, model_id=model_id)))
        item = record(result.get('metadata'))
        if result.get('executable') is not False or item.get('providerId') != provider or item.get('providerModelId') != model_id:
            bad_core()
        content = '<p>Identifier: ' + e(model_id) + '</p><p>Access: ' + e(item.get('accessClass', 'unknown')) + '</p><p>Execution is disabled.</p>'
        if enabled('PYTHON_MODEL_HUB_PREFERENCES_ENABLED'):
            prefs = record(await invoke(session, 'GET', '/v1/models/preferences'))
            favorite = any(x.get('providerId') == provider and x.get('modelId') == model_id for x in rows(prefs.get('favorites'), 100))
            inputs = hidden('provider', provider) + hidden('model_id', model_id)
            content += action(request, '/app/models/preference', inputs + hidden('operation', 'unfavorite' if favorite else 'favorite'), 'Remove favorite' if favorite else 'Save favorite')
            content += action(request, '/app/models/preference', inputs + hidden('operation', 'view'), 'Save to recent models')
        return ui(request, str(item.get('displayName', model_id)), content + link('/app/models', 'Back to catalog'))

    @app.post('/app/models/preference')
    async def model_preference(request: Request):
        if not catalog_enabled() or not enabled('PYTHON_MODEL_HUB_PREFERENCES_ENABLED'):
            raise HTTPException(404, 'Preferences disabled')
        values = await read_form(request)
        exact(values, 'provider', 'model_id', 'operation')
        session = await auth.current(request)
        provider, model_id = choice(values['provider'], PROVIDERS), model_identifier(values['model_id'])
        operation = choice(values['operation'], ('favorite', 'unfavorite', 'view'))
        payload = {'providerId': provider, 'modelId': model_id, 'action': 'view' if operation == 'view' else 'favorite'}
        if operation != 'view':
            payload['favorite'] = operation == 'favorite'
        result = record(await invoke(session, 'POST', '/v1/models/preferences', payload))
        key = 'recent' if operation == 'view' else 'favorites'
        present = any(item.get('providerId') == provider and item.get('modelId') == model_id for item in rows(result.get(key)))
        if present != (operation != 'unfavorite'):
            bad_core()
        return redirect(query('/app/models/detail', provider=provider, model_id=model_id))

    @app.get('/app/workspaces/{workspace_id}/activity')
    async def activity(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id, admin=True)
        if not enabled('PYTHON_ACTIVITY_READS_ENABLED'):
            return ui(request, 'Workspace activity', '<p>Activity reads are not enabled.</p>', row=row)
        params = {'limit': 25}
        path = workspace_path(workspace_id, 'activity')
        category = request.query_params.get('category')
        if category is not None:
            params['category'] = choice(category, ('graph',))
        stamp, identifier = request.query_params.get('before_created_at'), request.query_params.get('before_id')
        if (stamp is None) != (identifier is None):
            invalid()
        if stamp is not None:
            if len(stamp) > 40:
                invalid()
            params.update(before_created_at=stamp, before_id=uid(identifier))
        result = record(await invoke(session, 'GET', query(f'/v1/workspaces/{workspace_id}/activity', **params)))
        events = rows(result.get('events'), 25)
        if any(event.get('workspace_id') != str(workspace_id)
               or category == 'graph' and not str(event.get('event_type', '')).startswith('graph.')
               for event in events):
            bad_core()
        content = '<p>'+link(path, 'All activity')+' · '+link(query(path, category='graph'), 'Graph governance')+'</p>'
        content += listing([e(event.get('created_at')) + ' · ' + e(event.get('event_type')) for event in events])
        if result.get('next_cursor'):
            cursor = record(result['next_cursor'])
            page = {'before_created_at': cursor.get('created_at'), 'before_id': uid(cursor.get('id'), upstream=True)}
            if category is not None:
                page['category'] = category
            content += link(query(path, **page), 'Older events')
        return ui(request, 'Workspace activity', content, row=row)

    @app.get('/app/workspaces/{workspace_id}/usage')
    async def usage(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id, admin=True)
        if not enabled('PYTHON_USAGE_READS_ENABLED'):
            return ui(request, 'Workspace usage', '<p>Usage reads are not enabled.</p>', row=row)
        now = datetime.now(UTC).replace(microsecond=0)
        params = {'from_reserved_at': (now - timedelta(days=7)).isoformat(), 'to_reserved_at': now.isoformat(), 'limit': 25}
        result = record(await invoke(session, 'GET', query(f'/v1/workspaces/{workspace_id}/usage', **params)))
        if result.get('workspace_id') != str(workspace_id):
            bad_core()
        counts = record(result.get('counts'))
        content = '<p>Last 7 days. A reservation does not prove inference. Quota limit unavailable.</p><h2>Reservations</h2>' + listing([e(key) + ': ' + e(value) for key, value in counts.items()])
        content += '<h2>Settled usage</h2>'
        if result.get('settled_usage') is None:
            content += '<p>No settled usage.</p>'
        else:
            settled = record(result['settled_usage'])
            content += '<p>Reported total tokens: ' + e(settled.get('total_tokens')) + '</p>'
        content += '<h2>Recent accounting records</h2>' + listing([e(item.get('reserved_at')) + ' · ' + e(item.get('execution_state')) for item in rows(result.get('history'), 25)])
        content+=link(workspace_path(workspace_id,'compute'),'Compute allocation history')
        content+=link(workspace_path(workspace_id,'billing'),'Internal plans and invoices')
        content+=link(workspace_path(workspace_id,'billing/entitlements'),'Workspace feature entitlements and subscription lifecycle')
        return ui(request, 'Workspace usage', content, row=row)

    @app.get('/app/workspaces/{workspace_id}/compute')
    async def compute_page(request:Request,workspace_id:UUID):
        session,row=await access(request,workspace_id,admin=True)
        if not enabled('PYTHON_USAGE_READS_ENABLED'):
            raise HTTPException(404,'Usage disabled')
        workspace=str(workspace_id)
        report=record(await invoke(session,'POST','/v1/execution-policy',
            {'workspace_id':workspace,'scope':'capacity','timeline':True}))
        if report.get('workspace_id')!=workspace:
            bad_core()
        content='<p>Retained claims started this UTC month through '+e(report['day'])+'. Lease time counts reserved slots. Hardware utilization and charges are excluded.</p>'
        content+=listing([e(x['workload']+' · '+x['device_class']+' · '+str(x['attempts'])+' attempts · '
          +str(x['active'])+' active · '+str(x['succeeded'])+' succeeded · '+str(x['interrupted'])
          +' interrupted · '+str(x['lease_ms'])+' ms reserved') for x in rows(report['compute'],6)])
        return ui(request,'Compute allocations',content+link(workspace_path(workspace_id,'usage'),'Usage'),row=row)

    from web_billing import install_billing_forms
    install_billing_forms(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
                          read_form=read_form,redirect=redirect)

    from web_entitlements import install_entitlements
    install_entitlements(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
                         read_form=read_form,redirect=redirect)
    from web_providers import install_provider_forms
    model_picker=install_provider_forms(app, invoke, access, ui, action, hidden, read_form, redirect, importer)
    from web_training import install_training_forms
    install_training_forms(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,read_form=read_form)
    from web_knowledge_lifecycle import install_knowledge_lifecycle_forms
    install_knowledge_lifecycle_forms(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,read_form=read_form)
    from web_connectors import install_connector_forms
    connector_summary=install_connector_forms(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
                                               read_form=read_form,redirect=redirect)

    # Pure, deterministic workflow actions; arbitrary code and external tools
    # are not accepted by this UI or the underlying registry.
    def workflows_enabled():
        return enabled('THINKFRAME_WORKFLOWS_ENABLED') and enabled('THINKFRAME_RUST_TOOLS_ENABLED')

    from web_library import install_library
    asset_editor=install_library(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
                                 read_form=read_form,redirect=redirect,workflows_enabled=workflows_enabled)
    from web_media import install_media
    install_media(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
                  read_form=read_form,redirect=redirect,csrf_value=csrf_value,
                  workflows_enabled=workflows_enabled,transport=storage_transport)

    def search_plan(first, fallback):
        plan = []
        for query in (first, fallback):
            raw = json.dumps({"query": query}, ensure_ascii=False, separators=(",", ":"))
            if not query.strip() or len(query) > 256 or len(raw.encode()) > 512:
                raise HTTPException(422, "Enter two queries of 1–256 characters and at most 512 encoded bytes each.")
            node = dict(id="fallback" if plan else "search", tool="knowledge_search", input=raw)
            if plan:
                node["when"] = dict(node="search", field="count", matches=0)
            plan.append(node)
        return json.dumps(plan, indent=2, ensure_ascii=False)

    def knowledge_workflow_help():
        return ("<details><summary>Search workspace knowledge</summary><p>Each step returns a count and up to "
                "three excerpts you can access. The second query runs only when the first finds no matches.</p><pre>"
                + escape(search_plan("meeting notes", "minutes")) + "</pre></details>")

    @app.post('/app/workspaces/{workspace_id}/workflows/line-draft')
    async def workflow_line_draft(request: Request, workspace_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404, 'Workflows disabled')
        values = await read_form(request, max_bytes=100*1024)
        exact(values, 'tool', 'lines')
        _, row = await access(request, workspace_id)
        if row['role'] == 'viewer':
            raise HTTPException(403, 'Workflow execution not permitted')
        plan = line_plan(values['tool'], values['lines'])
        path = workspace_path(str(workspace_id), 'workflows')
        content = '<p>Review each step before queuing. Nothing has been saved or run.</p>'
        content += action(request, path, hidden('id', str(uuid4())) +
                          area('Workflow JSON (ordered nodes)', 'plan', 16000, plan), 'Queue workflow')
        return ui(request, 'Review workflow steps', content, row=row)

    @app.post('/app/workspaces/{workspace_id}/workflows/search-draft')
    async def workflow_search_draft(request: Request, workspace_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404, 'Workflows disabled')
        values = await read_form(request)
        exact(values, 'first', 'fallback')
        _, row = await access(request, workspace_id)
        if row['role'] == 'viewer':
            raise HTTPException(403, 'Workflow execution not permitted')
        plan = search_plan(values['first'], values['fallback'])
        path = workspace_path(str(workspace_id), 'workflows')
        content = '<p>Review both queries. Nothing has been saved or run.</p>'
        content += action(request, path, hidden('id', str(uuid4())) +
                          area('Workflow JSON (ordered nodes)', 'plan', 16000, plan), 'Queue workflow')
        return ui(request, 'Review search draft', content, row=row)

    async def workflow_read(session, workspace, identifier):
        result = bound(await invoke(session, 'POST', '/v1/workflows',
            {'operation':'read','workspace_id':workspace,'id':identifier}), workspace, identifier)
        if (result.get('kind') != 'workflow_run' or result.get('resource_id') != identifier
                or result.get('actor_id') != str(session.user_id) or result.get('state') not in STATES):
            bad_core()
        return result

    @app.get('/app/workspaces/{workspace_id}/workflows')
    async def workflows(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if not workflows_enabled():
            content = '<p role="status">Local workflow execution is disabled.</p>'
            if row['role'] != 'viewer':
                content += link(workspace_path(workspace_id, 'library/workflow'), 'Edit and version workflow templates')
                content += asset_editor(request, str(workspace_id), 'workflow')
            return ui(request, 'Workflows', content, row=row)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'workflows')
        history = rows(await invoke(session, 'POST', '/v1/workflows',
            {'operation':'list','workspace_id':workspace}, array=True),10)
        links = []
        for job in history:
            job = bound(job, workspace)
            if job.get('kind') != 'workflow_run' or job.get('state') not in STATES:
                bad_core()
            links.append(link(path + '/' + job['id'], job['id']) + ' · ' + e(job['state']))
        content = '<p>Compose up to eight pure tool nodes. No external actions, code execution or hosted model calls.</p>'
        if row['role'] != 'viewer':
            content += link(workspace_path(workspace,'library/workflow'),'Private versions and workflow marketplace')
            content += knowledge_workflow_help()
            content += action(request, path + '/line-draft',
                              select('Tool per line', 'tool', LINE_TOOLS) +
                              area('2–8 nonblank lines', 'lines', 8192), 'Prepare one step per line')
            content += action(request, path + '/search-draft',
                              input_box('First knowledge query', 'first', limit=256) +
                              input_box('Fallback knowledge query', 'fallback', limit=256), 'Prepare search draft')
            example = json.dumps([{'id':'stats','tool':'text_stats','input':'Example text'},{'id':'hash','tool':'sha256','from_node':'stats'}], indent=2)
            content += action(request, path, hidden('id', str(uuid4())) + area('Workflow JSON (ordered nodes)', 'plan', 16000, example), 'Queue workflow')
        if schedules_enabled():
            content += '<p>'+link(workspace_path(workspace,'workflow-schedules'),'Manage schedules and authenticated triggers')+'</p>'
        return ui(request, 'Workflows', content + '<h2>Recent runs</h2>' + listing(links), row=row)

    @app.post('/app/workspaces/{workspace_id}/workflows')
    async def workflow_submit(request: Request, workspace_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404, 'Workflows disabled')
        values = await read_form(request, max_bytes=80*1024)
        exact(values, 'id', 'plan')
        session, row = await access(request, workspace_id)
        if row['role'] == 'viewer':
            raise HTTPException(403, 'Workflow execution not permitted')
        try:
            plan = decode_execution_json(text(values['plan'], 16000))
        except (ValueError, RecursionError):
            invalid()
        if not isinstance(plan,list) or not 1<=len(plan)<=8:
            invalid()
        workspace, identifier = str(workspace_id), uid(values['id'])
        result = bound(await invoke(session,'POST','/v1/workflows',
            {'operation':'submit','workspace_id':workspace,'id':identifier,'plan':plan}),workspace,identifier)
        if result.get('kind') != 'workflow_run' or result.get('resource_id') != identifier:
            bad_core()
        return redirect(workspace_path(workspace,'workflows/'+identifier))

    @app.get('/app/workspaces/{workspace_id}/workflows/{run_id}')
    async def workflow_detail(request: Request, workspace_id: UUID, run_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404, 'Workflows disabled')
        session, row = await access(request, workspace_id)
        workspace, identifier = str(workspace_id), str(run_id)
        run = await workflow_read(session,workspace,identifier)
        path = workspace_path(workspace,'workflows/'+identifier)
        content = '<p role="status">State: ' + e(run['state']) + '</p>'
        if run.get('result') is not None:
            content += '<h2>Node output</h2><pre>' + e(json.dumps(record(run['result']),indent=2,ensure_ascii=False)) + '</pre>'
        if run['state'] == 'succeeded' and durable_local_available() and row['role'] != 'viewer':
            choices = workflow_choices(workflow_outputs(run))
            if choices:
                content += '<h2>Continue with a local agent</h2><p>Review the result above. Citation numbers start at 1 in search order. The combined prompt must fit 2,000 bytes.</p>'
                content += action(request, path+'/continue', hidden('id', str(uuid4())) +
                    select('Completed step', 'node', choices) + area('Objective', 'objective', 600) +
                    confirm('Copy this result and objective into a new local team run'), 'Save and queue objective')
        if run.get('error_code'):
            content += '<p role="alert">' + e(run['error_code']) + '</p>'
        if run['state'] not in TERMINAL:
            content += link(path+'/progress','View live node progress')
            content += panel(path) + action(request,path+'/cancel',confirm('Cancel this run'),'Cancel run')
        return ui(request,'Workflow run',content+link(workspace_path(workspace,'workflows'),'Back to workflows'),row=row)

    def workflow_outputs(run):
        if run['state'] != 'succeeded' or not run.get('result'):
            return {}
        nodes = record(record(run['result']).get('nodes'))
        return {key: data for key, data in nodes.items() if isinstance(data, dict)
                and 'skipped' not in data and re.fullmatch(r'[a-z][a-z0-9_-]{0,39}', key)}

    def workflow_choices(outputs):
        choices = {}
        for key, data in outputs.items():
            choices[key] = (key, None)
            for ranks in citation_options(data):
                label = key + ' · citations ' + ', '.join(map(str, ranks))
                choices[label] = (key, ranks)
        return choices

    @app.post('/app/workspaces/{workspace_id}/workflows/{run_id}/continue')
    async def continue_workflow(request: Request, workspace_id: UUID, run_id: UUID):
        if not workflows_enabled() or not durable_local_available():
            raise HTTPException(404, 'Local workflow handoff unavailable')
        values = await read_form(request)
        exact(values, 'id', 'node', 'objective', 'confirm')
        session, row = await access(request, workspace_id)
        if row['role'] == 'viewer' or values['confirm'] != 'yes':
            raise HTTPException(403, 'Confirmation required')
        workspace, source, identifier = str(workspace_id), str(run_id), uid(values['id'])
        objective = text(values['objective'], 2000)
        outputs = workflow_outputs(await workflow_read(session, workspace, source))
        choices = workflow_choices(outputs)
        node, ranks = choices[choice(values['node'], choices)]
        prompt = workflow_prompt(objective, source, node, outputs[node], ranks)
        if len(prompt.encode()) > 2000:
            raise HTTPException(413, 'Combined objective and result exceed 2,000 bytes')
        result = bound(await invoke(session,'POST','/v1/local/runs', dict(
            operation='workflow_objective', workspace_id=workspace, id=identifier, workflow_id=source,
            objective=objective, node=node, consent=True,
            **({'citation_ranks': ranks} if ranks else {}))), workspace, identifier)
        if (result.get('actor_id') != str(session.user_id) or result.get('resource_id') != identifier
                or result.get('kind') != 'local_chat' or result.get('mode') != 'team'
                or result.get('prompt') != prompt or result.get('max_output') != 512
                or result.get('parent_id') is not None):
            bad_core()
        return redirect(workspace_path(workspace,'local-runs/'+identifier))

    @app.get('/app/workspaces/{workspace_id}/workflows/{run_id}/progress')
    async def workflow_progress(request: Request,workspace_id: UUID,run_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404,'Workflows disabled')
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(run_id)
        job=bound(await invoke(session,'POST','/v1/workflows',
            {'operation':'progress','workspace_id':workspace,'id':identifier}),workspace,identifier)
        if job.get('actor_id')!=str(session.user_id) or job.get('state') not in STATES:
            bad_core()
        path=workspace_path(workspace,'workflows/'+identifier)
        content='<p>Attempt '+e(job.get('attempt'))+' · '+e(job['state'])+'</p>'
        content+=listing([e(n.get('id'))+' · '+e(n.get('tool'))+' · '+e(n.get('state'))
                          for n in rows(job.get('nodes'),8)])
        return ui(request,'Workflow activity',content+link(path+'/progress','Refresh')+' · '+link(path,'Open run'),row=row)

    @app.get('/app/workspaces/{workspace_id}/workflows/{run_id}/events')
    async def workflow_events(request: Request, workspace_id: UUID, run_id: UUID):
        async def load():
            if not workflows_enabled():
                raise HTTPException(404, 'Workflows disabled')
            session,_ = await access(request, workspace_id)
            return await workflow_read(session, str(workspace_id), str(run_id))
        return await streams.response(request, load, kind="workflow")

    @app.post('/app/workspaces/{workspace_id}/workflows/{run_id}/cancel')
    async def workflow_cancel(request: Request, workspace_id: UUID, run_id: UUID):
        if not workflows_enabled():
            raise HTTPException(404, 'Workflows disabled')
        values = await read_form(request)
        exact(values,'confirm')
        if values['confirm'] != 'yes':
            invalid()
        session,_ = await access(request,workspace_id)
        workspace, identifier = str(workspace_id), str(run_id)
        await workflow_read(session,workspace,identifier)
        result = record(await invoke(session,'POST','/v1/workflows',
            {'operation':'cancel','workspace_id':workspace,'id':identifier}))
        if result.get('status') not in {'CANCEL_REQUESTED','CANCELLED','SUCCEEDED','FAILED','RECONCILIATION_REQUIRED'}:
            bad_core()
        return redirect(workspace_path(workspace,'workflows/'+identifier))

    def schedules_enabled():
        return workflows_enabled() and enabled('THINKFRAME_WORKFLOW_SCHEDULES_ENABLED')

    def schedule_bound(value, workspace, actor, identifier=None):
        item = bound(value, workspace, identifier)
        if (item.get('actor_id') != actor or item.get('trigger_kind') not in {'interval','webhook'}
                or item.get('state') not in {'active','paused','finished','revoked','expired'}
                or type(item.get('revision')) is not int or not 1 <= item['revision'] <= 2147483647
                or type(item.get('max_runs')) is not int or not 1 <= item['max_runs'] <= 100
                or type(item.get('runs_created')) is not int or not 0 <= item['runs_created'] <= item['max_runs']):
            bad_core()
        return item

    @app.get('/app/workspaces/{workspace_id}/workflow-schedules')
    async def workflow_schedules(request: Request, workspace_id: UUID):
        if not schedules_enabled():
            raise HTTPException(404,'Workflow schedules disabled')
        session,row = await access(request,workspace_id)
        workspace,actor = str(workspace_id),str(session.user_id)
        path = workspace_path(workspace,'workflow-schedules')
        history = rows(await invoke(session,'POST','/v1/workflow-schedules',
            {'operation':'list','workspace_id':workspace},array=True),20)
        content = '<p>Schedules expire after seven days. Pause and revoke affect future runs. Only the owner of a schedule can trigger it with an event identifier.</p>'
        adaptive=''
        if durable_local_available() and enabled('THINKFRAME_SCHEDULED_OBJECTIVES'):
            adaptive=('<fieldset><legend>Optional local objective</legend>'
                '<p>Use the result of one successful node for local inference. Each run can retain a copy and consumes workspace capacity.</p>'
                '<label>Source node ID<input name="objective_node" maxlength="40"></label>'
                '<label>Instructions<textarea name="objective" maxlength="600"></textarea></label>'
                +select('Process the answer','answer_tool',('none','text_stats','sha256'))
                +'<label>Optional branch array in JSON, instead of an answer tool (local objective parents accept when: complete or partial)<textarea name="branches" maxlength="6000"></textarea></label>'
                '<label><input type="checkbox" name="allow_objective" value="yes">Authorize these local objectives and downstream steps for every scheduled run</label></fieldset>')
        if row['role'] != 'viewer':
            content += link(workspace_path(workspace,'library/workflow'),'Private versions and workflow marketplace')
            content += knowledge_workflow_help()
            example = json.dumps([{'id':'stats','tool':'text_stats','input':'Example text'}],indent=2)
            content += action(request,path,hidden('id',str(uuid4()))+input_box('Title','title')
                +area('Ordered workflow JSON','plan',16000,example)+select('Trigger kind','trigger_kind',('interval','webhook'))
                +input_box('Interval minutes (ignored for webhook)','interval_minutes',60,kind='number',min_value=15,max_value=1440)
                +input_box('Maximum runs','max_runs',10,kind='number',min_value=1,max_value=100)
                +adaptive+confirm('Authorize this bounded workflow until it expires'),'Create schedule')
        for raw in history:
            item=schedule_bound(raw,workspace,actor)
            content += '<section><h2>'+e(item['title'])+'</h2><p>'+e(item['state'])+' · '+e(item['trigger_kind'])+' · '+e(item['runs_created'])+'/'+e(item['max_runs'])+' runs</p>'
            content += '<p>Next: '+e(item.get('next_at') or 'Not scheduled')+' · Expires: '+e(item['expires_at'])+'</p>'
            content += '<p>Last outcome: '+e(item.get('last_outcome') or 'None')+'</p>'
            if item.get('last_job_id'):
                content += link(workspace_path(workspace,'workflows/'+uid(item['last_job_id'],upstream=True)),'Open last run')
            content += '<details><summary>Immutable plan</summary><pre>'+e(json.dumps(rows(item['plan'],8),indent=2,ensure_ascii=False))+'</pre></details>'
            target=path+'/'+item['id']
            content+=link(target+'/history','Show retained runs')
            if item.get('objective'):
                content+='<p>From '+e(item.get('objective_node'))+' · '+e(item['objective'])+'</p>'
                content+='<pre>'+e(json.dumps(item.get('branches') or item.get('answer_tool'),ensure_ascii=False))+'</pre>'
            if row['role']!='viewer':
                content+=action(request,target+'/halt',hidden('revision',str(item['revision']))+
                    confirm('Permanently stop this schedule and request cancellation of outstanding jobs from every retained run'),'Stop schedule and jobs')
            if row['role'] != 'viewer' and item['state'] in {'active','paused'}:
                for op in (('pause','revoke') if item['state']=='active' else ('resume','revoke')):
                    content += action(request,path+'/'+item['id']+'/'+op,hidden('revision',str(item['revision']))+confirm(op.capitalize()+' future dispatch'),op.capitalize())
                if item['state']=='active' and item['trigger_kind']=='webhook':
                    content += action(request,path+'/'+item['id']+'/trigger',hidden('event_id',str(uuid4()))+confirm('Dispatch this event once'),'Trigger now')
            content += '</section>'
        if not history:
            content += '<p>No schedules yet.</p>'
        return ui(request,'Workflow schedules',content+link(workspace_path(workspace,'workflows'),'Back to workflows'),row=row)

    @app.get('/app/workspaces/{workspace_id}/workflow-schedules/{schedule_id}/history')
    async def schedule_history(request: Request,workspace_id: UUID,schedule_id: UUID,before: UUID|None=None):
        if not schedules_enabled():
            raise HTTPException(404,'Schedules disabled')
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(schedule_id)
        recent=workspace_path(workspace,'workflow-schedules/'+identifier+'/history')
        cursor=str(before) if before else None
        page=bound(await invoke(session,'POST','/v1/workflow-schedules',
            {'operation':'history','id':identifier,'workspace_id':workspace,'before':cursor}),workspace,identifier)
        if page.get('actor_id')!=str(session.user_id) or page.get('before')!=cursor or type(page.get('more')) is not bool:
            bad_core()
        events=rows(page.get('events'),10)
        content=link(recent,'Latest runs') if events else '<p>No retained runs.</p>'
        for event in events:
            root=uid(event.get('job_id'),upstream=True)
            steps=rows(event.get('steps'),8)
            if not steps or steps[0].get('job_id')!=root:
                bad_core()
            content+='<section><h2>'+e(event.get('created_at'))+'</h2>'
            for part in steps:
                content+='<p>'+e(part.get('kind'))+' · '+e(part.get('state') or part.get('outcome'))
                if part.get('cancel_requested'):
                    content+=' · cancellation requested'
                if part.get('job_id'):
                    job=uid(part['job_id'],upstream=True)
                    if part.get('kind')=='branch':
                        content+=' · '+e(job)
                    else:
                        area_name='local-runs/' if part.get('kind')=='objective' else 'workflows/'
                        content+=' · '+link(workspace_path(workspace,area_name+job),'Open job')
                content+='</p>'
            content+='</section>'
        if page['more'] and events:
            content+=link(query(recent,before=events[-1]['job_id']),'Older runs')
        return ui(request,'Schedule history',content+' · '+link(workspace_path(workspace,'workflow-schedules'),'Schedules'),row=row)

    @app.post('/app/workspaces/{workspace_id}/workflow-schedules')
    async def workflow_schedule_create(request: Request,workspace_id: UUID):
        if not schedules_enabled():
            raise HTTPException(404,'Workflow schedules disabled')
        values=await read_form(request,max_bytes=80*1024)
        extra={'objective_node','objective','branches','answer_tool','allow_objective'}
        exact({k:v for k,v in values.items() if k not in extra},'id','title','plan','trigger_kind','interval_minutes','max_runs','confirm')
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Schedule creation not permitted')
        if values['confirm']!='yes':
            invalid()
        try:
            plan=decode_execution_json(text(values['plan'],16000))
        except (ValueError,RecursionError):
            invalid()
        if not isinstance(plan,list) or not 1<=len(plan)<=8:
            invalid()
        workspace,identifier=str(workspace_id),uid(values['id'])
        kind=choice(values['trigger_kind'],('interval','webhook'))
        payload={'operation':'create','workspace_id':workspace,'id':identifier,
                 'title':text(values['title'],120),'plan':plan,'trigger_kind':kind,
                 'interval_minutes':integer(values['interval_minutes'],15,1440) if kind=='interval' else None,
                 'max_runs':integer(values['max_runs'],1,100),'consent':True}
        tool=choice(values.get('answer_tool','none'),('none','text_stats','sha256'))
        if any(values.get(k) for k in extra-{'answer_tool'}) or tool!='none':
            if (values.get('allow_objective')!='yes' or not durable_local_available()
                    or not enabled('THINKFRAME_SCHEDULED_OBJECTIVES')):
                invalid()
            payload.update(objective_node=text(values.get('objective_node'),40),
                           objective=text(values.get('objective'),1000),objective_consent=True)
            if tool!='none':
                payload['answer_tool']=tool
            if values.get('branches'):
                try:
                    branches=decode_execution_json(text(values['branches'],6000))
                except (ValueError,RecursionError):
                    invalid()
                if tool!='none' or not isinstance(branches,list) or not 1<=len(branches)<=6:
                    invalid()
                payload['branches']=branches
        schedule_bound(await invoke(session,'POST','/v1/workflow-schedules',payload),workspace,str(session.user_id),identifier)
        return redirect(workspace_path(workspace,'workflow-schedules'))

    @app.post('/app/workspaces/{workspace_id}/workflow-schedules/{schedule_id}/{operation}')
    async def workflow_schedule_action(request: Request,workspace_id: UUID,schedule_id: UUID,operation: str):
        if not schedules_enabled():
            raise HTTPException(404,'Workflow schedules disabled')
        choice(operation,('pause','resume','revoke','trigger','halt'))
        values=await read_form(request)
        exact(values,'confirm','event_id' if operation=='trigger' else 'revision')
        if values['confirm']!='yes':
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Schedule change not permitted')
        workspace,identifier=str(workspace_id),str(schedule_id)
        payload={'operation':operation,'workspace_id':workspace,'id':identifier}
        if operation=='trigger':
            payload['event_id']=uid(values['event_id'])
            job=bound(await invoke(session,'POST','/v1/workflow-schedules',payload),workspace)
            if job.get('actor_id')!=str(session.user_id) or job.get('kind')!='workflow_run' or job.get('resource_id')!=job['id']:
                bad_core()
            return redirect(workspace_path(workspace,'workflows/'+job['id']))
        payload['revision']=integer(values['revision'],1,2147483647)
        if operation=='halt':
            payload['consent']=True
        schedule_bound(await invoke(session,'POST','/v1/workflow-schedules',payload),workspace,str(session.user_id),identifier)
        return redirect(workspace_path(workspace,'workflow-schedules'))

    def durable_local_available():
        return enabled('THINKFRAME_LOCAL_DURABLE_ENABLED') and enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED')

    async def local_run_read(session, workspace, identifier):
        data = bound(await invoke(session,'POST','/v1/local/runs',
            {'operation':'read','workspace_id':workspace,'id':identifier}),workspace,identifier)
        if (data.get('kind')!='local_chat' or data.get('resource_id')!=identifier
                or data.get('mode') not in {'chat','team'} or data.get('state') not in STATES
                or not isinstance(data.get('prompt'),str) or len(data['prompt'].encode())>4000):
            bad_core()
        return data

    def local_run_form(request, path, *, parent=None, team_only=False):
        fields=hidden('id',str(uuid4()))+hidden('parent_id',parent or '')
        fields+=hidden('mode','chat') if parent else (hidden('mode','team') if team_only else select('Execution mode','mode',('chat','team')))
        if not parent and enabled('THINKFRAME_DURABLE_TOOL_GRANTS') and enabled('THINKFRAME_RUST_TOOLS_ENABLED'):
            fields+=('<fieldset><legend>Optional team inspection</legend>'
                '<p>Only the first selected role may inspect the original prompt. Retrieved context stays outside the tool.</p>'
                +select('Recipient','recipient',('answer','analyze','outline','compose','critique'))
                +select('Operation','inspection',('none','text_stats','sha256','line_diff'))
                +'<label><input type="checkbox" name="inspect_once" value="yes">Authorize this inspection once</label></fieldset>')
            fields+=('<fieldset><legend>Explicit model/tool graph (optional)</legend>'
                '<p>Choose team mode. Leave the single inspection set to none. Supply one to three ordered nodes; each tool must have consent true and receives only the exact original message.</p>'
                +area('Graph JSON (leave blank for adaptive execution)','explicit_graph',8192)
                +'<label><input type="checkbox" name="graph_consent" value="yes">Authorize each listed tool once on this exact message</label></fieldset>')
        if not parent and enabled("PYTHON_SEMANTIC_KNOWLEDGE_ENABLED"):
            fields+='<fieldset><legend>Optional private retrieval</legend><label><input type="checkbox" name="documents" value="yes">Retrieve visible documents</label><label>Optional collection<input maxlength="80" name="collection"></label><label><input type="checkbox" value="yes" name="memories">Retrieve visible memories</label></fieldset>'
        fields+=importer(path.split('/')[3])
        return action(request,path,fields+area('Message or team task' ,'prompt',4000)
            +input_box('Maximum output tokens','max_tokens',256,kind='number',min_value=1,max_value=512)
            ,'Continue conversation' if parent else 'Queue local run')

    @app.get('/app/workspaces/{workspace_id}/local-runs')
    async def local_runs(request: Request, workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        path=workspace_path(workspace,'local-runs')
        if not durable_local_available():
            return ui(request,'Local runs','<p role="status">Durable local AI is disabled. Existing runs may be opened by ID when local storage is available.</p>'+link(workspace_path(workspace,'local-ai'),'Local AI'),row=row)
        history=rows(await invoke(session,'POST','/v1/local/runs',{'operation':'list','workspace_id':workspace},array=True),10)
        items=[]
        for entry in history:
            entry=bound(entry,workspace)
            if entry.get('kind')!='local_chat' or entry.get('state') not in STATES or entry.get('mode') not in {'chat','team'}:
                bad_core()
            items.append(link(path+'/'+entry['id'],entry['mode']+' · '+entry['state']))
        content='<p>Stored on your configured local database for up to seven days of access. A team run lets ThinkFrame decide whether the local model should delegate specialist tasks. No hosted model is called.</p>'
        if row['role']!='viewer':
            content+=link(workspace_path(workspace,'library/agent'),'Private presets and agent marketplace')
            content+=local_run_form(request,path)
        return ui(request,'Local AI runs',content+'<h2>Recent runs</h2>'+listing(items)+link(workspace_path(workspace,'local-ai'),'Single request (not saved)'),row=row)

    @app.post('/app/workspaces/{workspace_id}/local-runs')
    async def local_run_submit(request: Request, workspace_id: UUID):
        if not durable_local_available():
            raise HTTPException(404,'Durable local inference disabled')
        values=await read_form(request,max_bytes=32*1024)
        collection=values.pop('collection','').strip()
        retrieval={k:values.pop(k) for k in ('documents','memories') if k in values}
        graph=values.pop('explicit_graph','')
        graph_consent=values.pop('graph_consent','')
        exact({k:v for k,v in values.items() if k not in {'recipient','inspection','inspect_once'}},
              'id','parent_id','mode','prompt','max_tokens')
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Local execution not permitted')
        workspace,identifier=str(workspace_id),uid(values['id'])
        mode=choice(values['mode'],('chat','team'))
        parent=uid(values['parent_id']) if values['parent_id'] else None
        if mode=='team' and parent:
            invalid()
        body={'operation':'submit','workspace_id':workspace,'id':identifier,
              'mode':mode,'prompt':text(values['prompt'],2000 if mode=='team' else 4000),
              'max_output':integer(values['max_tokens'],1,512),'parent_id':parent}
        if collection or retrieval:
            if (parent or not enabled('PYTHON_SEMANTIC_KNOWLEDGE_ENABLED')
                    or collection and 'documents' not in retrieval or any(v!='yes' for v in retrieval.values())):
                invalid()
            body.update(collection=collection or None,use_documents='documents' in retrieval,use_memories='memories' in retrieval)
        inspection=choice(values.get('inspection','none'),('none','text_stats','sha256','line_diff'))
        if inspection!='none' or values.get('inspect_once'):
            if (inspection=='none' or values.get('inspect_once')!='yes' or mode!='team'
                    or not enabled('THINKFRAME_DURABLE_TOOL_GRANTS') or not enabled('THINKFRAME_RUST_TOOLS_ENABLED')):
                invalid()
            roles=['analyze','outline','compose','critique']
            body.update(grant={'agent':choice(values.get('recipient'),['answer',*roles]),'tool':inspection},
                        policy={'roles':roles,'support_tokens':768,'parallelism':2})
        if graph.strip() or graph_consent:
            if (not graph.strip() or graph_consent!='yes' or mode!='team' or parent or 'grant' in body
                    or not enabled('THINKFRAME_DURABLE_TOOL_GRANTS') or not enabled('THINKFRAME_RUST_TOOLS_ENABLED')
                    or len(graph.encode())>8192):
                invalid()
            try:
                plan=decode_execution_json(graph)
            except (ValueError,RecursionError):
                invalid()
            if not isinstance(plan,dict) or set(plan)!={'explicit','tasks'} or plan['explicit'] is not True or not isinstance(plan['tasks'],list) or not 1<=len(plan['tasks'])<=3:
                invalid()
            # The core remains the authority for the complete DAG and grant contract.
            body.update(explicit_plan=plan,policy={'roles':['analyze','outline','compose','critique'],'support_tokens':768,'parallelism':2})
        result=bound(await invoke(session,'POST','/v1/local/runs',body),workspace,identifier)
        if (result.get('grant')!=body.get('grant') or result.get('explicit_plan')!=body.get('explicit_plan')
                or result.get('actor_id')!=str(session.user_id) or result.get('prompt')!=body['prompt']):
            bad_core()
        if result.get('kind')!='local_chat' or result.get('mode')!=mode or result.get('parent_id')!=parent:
            bad_core()
        return redirect(workspace_path(workspace,'local-runs/'+identifier))

    @app.get('/app/workspaces/{workspace_id}/local-runs/{run_id}')
    async def local_run_detail(request: Request,workspace_id: UUID,run_id: UUID):
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(run_id)
        result=await local_run_read(session,workspace,identifier)
        path=workspace_path(workspace,'local-runs/'+identifier)
        content='<p role="status">State: '+e(result['state'])+'</p><p>Mode: '+e(result['mode'])+'</p><h2>Message</h2><pre>'+e(result['prompt'])+'</pre>'
        if result.get('model_route'):
            route=record(result['model_route'])
            content+='<h2>Bound model route</h2><p>'+e(route['alias'])+'</p>'
            if route.get('mode')=='registered':
                content+='<p>'+e(route['engine'])+' · '+e(route['device_identity'])+' · revision '+e(route['revision'])+'</p>'
        if result.get('prompt_accounting') is not None:
            try:
                budget = PromptAccounting.model_validate_json(json.dumps(result['prompt_accounting']))
            except (TypeError, ValueError):
                bad_core()
            if len(budget.nodes) > 16 or any(str(item.run_id) != identifier for item in budget.nodes):
                bad_core()
            content += '<h2>Shared token budget</h2>'
            content += f'<p>Input · {budget.input_reserved} of {budget.input_limit} reserved · {budget.input_remaining} remaining</p>'
            content += f'<p>Output · {budget.output_reserved} of {budget.output_limit} reserved · {budget.output_remaining} remaining</p>'
            if budget.nodes:
                used = sum(item.actual_output_tokens or 0 for item in budget.nodes)
                held = sum(item.output_tokens for item in budget.nodes if item.state != 'settled')
                content += f'<p>This run · {used} output tokens confirmed · {held} reserved without a final count</p>'
                if result['state'] in TERMINAL and any(item.state in ('dispatched', 'uncertain') for item in budget.nodes):
                    content += '<p role="status">Some model calls have no confirmed usage. Review the steps before retrying.</p>'
            for item in budget.nodes:
                content += f'<p>{e(item.node)} · {item.state} · {item.input_tokens} input reserved · {item.output_tokens} output reserved'
                if item.actual_output_tokens is not None:
                    content += f' · {item.actual_output_tokens} output used'
                if item.blocked_reason:
                    content += ' · ' + e(item.blocked_reason)
                content += '</p>'
        if result.get('knowledge_refs'):
            content+='<h2>Knowledge references</h2>'+listing([
                e(ref['kind'])+' · '+e(uid(ref.get('id'),upstream=True))+
                (' · revision '+e(ref['revision'])+' · excerpt '+e(ref.get('ordinal')) if ref.get('revision') else '')
                for ref in rows(result['knowledge_refs'],6)])
        if result.get('node_tool_activity'):
            content+='<h2>Individual tool permissions</h2>'
            for item in rows(result['node_tool_activity'],3):
                task=item.get('task_id')
                if not isinstance(task,str) or not re.fullmatch(r'[a-z][a-z0-9_-]{0,23}',task):
                    bad_core()
                state=item.get('state')
                label='outcome unresolved' if state=='requested' and item.get('dispatched_at') else state
                content+='<p>'+e(task)+' · '+e(item.get('agent'))+' · '+e(item.get('tool'))+' · '+e(label)+'</p>'
                content+='<p>Payload SHA-256: '+e(item.get('payload_digest'))+' · Expires '+e(item.get('expires_at'))+'</p>'
                if item.get('invocation_id'):
                    content+='<p>Invocation '+e(uid(item['invocation_id'],upstream=True))+'</p>'
                if result['state'] not in TERMINAL and state in ('available','requested') and not item.get('dispatched_at') and not item.get('revoked_at'):
                    content+=action(request,path+'/revoke_node_tool',hidden('task_id',task)+confirm('Revoke only '+task),'Revoke '+task)
        if result.get('grant'):
            grant=record(result['grant'])
            state = ('revoked' if result.get('tool_revoked_at') else
                     'outcome unresolved' if result.get('tool_dispatched_at') and result.get('tool_state')=='requested'
                     else result.get('tool_state') or 'No recorded invocation')
            content+='<p>Inspection · '+e(grant['agent'])+' · '+e(grant['tool'])+' · '+e(state)+'</p>'
            if result.get('tool_task_id'):
                content+='<p>Assignment '+e(result['tool_task_id'])+'</p>'
            if (result['state'] not in TERMINAL and not result.get('tool_revoked_at')
                    and not result.get('tool_dispatched_at') and (not result.get('tool_invocation')
                    or result.get('tool_task_id') and result.get('tool_state')=='requested')):
                content+=action(request,path+'/revoke_tool',confirm('Revoke this unused inspection permission'),'Revoke tool permission')
        if result['state'] not in TERMINAL and result.get('activity'):
            activity = rows(result['activity'], 4)
            content += '<h2>Current agent activity</h2>' + listing([
                e(item.get('role')) + ' · ' + e(item.get('state')) for item in activity
            ])
        if result.get('result') is not None:
            data=record(result['result'])
            if data.get('model')!='thinkframe-local' or data.get('cost_status')!='local_no_provider_charge':
                bad_core()
            if not isinstance(data.get('text'),str) or len(data['text'].encode())>12000:
                bad_core()
            content+='<h2>Response</h2><pre>'+e(data['text'])+'</pre>'
            content+=link(path+'/download', 'Download response')
            if result['mode']=='team' or len(data.get('steps', [])) > 1 or data.get('incomplete_tasks'):
                content+='<h2>Agent activity</h2>'+listing([e(item.get('role'))+'<pre>'+e(item.get('text'))+'</pre>' for item in rows(data.get('steps'),4)])
            if data.get('incomplete_tasks'):
                content += '<p role="status">Some specialist assignments could not be completed.</p>'
            content+='<p>Recorded output tokens: '+e(data.get('total_completion_tokens'))+' · No hosted provider charge</p>'
        if result.get('error_code'):
            content+='<p role="alert">'+e(result['error_code'])+'</p>'
        if result['state'] not in TERMINAL:
            content+=panel(path)+action(request,path+'/cancel',confirm('Cancel this local run'),'Cancel run')
        else:
            if result['mode']=='chat' and result['state']=='succeeded' and durable_local_available() and row['role']!='viewer':
                content+='<h2>Continue from this response</h2><p>Uses this turn as context; longer history is not automatically included.</p>'+local_run_form(request,workspace_path(workspace,'local-runs'),parent=identifier)
            content+=action(request,path+'/forget',confirm('Remove this local run and its result'),'Forget run')
        if result.get('parent_id'):
            content+='<p>'+link(workspace_path(workspace,'local-runs/'+uid(result['parent_id'],upstream=True)),'Previous turn')+'</p>'
        return ui(request,'Local AI run',content+link(workspace_path(workspace,'local-runs'),'Back to runs'),row=row)

    @app.get('/app/workspaces/{workspace_id}/local-runs/{run_id}/events')
    async def local_run_events(request: Request, workspace_id: UUID, run_id: UUID):
        async def load():
            session,_ = await access(request, workspace_id)
            return await local_run_read(session, str(workspace_id), str(run_id))
        return await streams.response(request, load, kind="local")

    @app.get('/app/workspaces/{workspace_id}/local-runs/{run_id}/download')
    async def local_run_download(request: Request, workspace_id: UUID, run_id: UUID):
        from fastapi.responses import PlainTextResponse

        session, _ = await access(request, workspace_id)
        run = await local_run_read(session, str(workspace_id), str(run_id))
        if run['state'] != 'succeeded' or run.get('result') is None:
            raise HTTPException(404, 'Response unavailable')
        result = record(run['result'])
        output = result.get('text')
        if not isinstance(output, str) or not 1 <= len(output.encode()) <= 12000:
            bad_core()
        return PlainTextResponse(output, headers={
            'Content-Disposition': 'attachment; filename="thinkframe-response.txt"',
            'Cache-Control': 'no-store',
            'X-Content-Type-Options': 'nosniff',
        })

    @app.post('/app/workspaces/{workspace_id}/local-runs/{run_id}/{operation}')
    async def local_run_action(request: Request,workspace_id: UUID,run_id: UUID,operation: str):
        operation=choice(operation,('cancel','forget','revoke_tool','revoke_node_tool'))
        values=await read_form(request)
        task=None
        if operation=='revoke_node_tool':
            exact(values,'confirm','task_id')
            task=values.pop('task_id')
            if not re.fullmatch(r'[a-z][a-z0-9_-]{0,23}',task):
                invalid()
        exact(values,'confirm')
        if values['confirm']!='yes':
            invalid()
        session,_=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(run_id)
        prior=await local_run_read(session,workspace,identifier)
        if task is not None and not any(item.get('task_id')==task and item.get('state') in ('available','requested') and not item.get('dispatched_at') for item in rows(prior.get('node_tool_activity') or [],3)):
            raise HTTPException(409,'Permission unavailable')
        result=record(await invoke(session,'POST','/v1/local/runs',{'operation':operation,'workspace_id':workspace,'id':identifier,
            **({'consent':True} if operation in ('revoke_tool','revoke_node_tool') else {}),
            **({'task_id':task} if task is not None else {})}))
        if operation=='revoke_node_tool':
            if (result.get('id')!=identifier or result.get('workspace_id')!=workspace
                    or result.get('actor_id')!=str(session.user_id) or result.get('explicit_plan')!=prior.get('explicit_plan')
                    or not any(item.get('task_id')==task and item.get('state')=='revoked' for item in rows(result.get('node_tool_activity'),3))):
                bad_core()
            return redirect(workspace_path(workspace,'local-runs/'+identifier))
        if operation=='revoke_tool':
            if result.get('id')!=identifier or result.get('workspace_id')!=workspace or not result.get('tool_revoked_at'):
                bad_core()
            return redirect(workspace_path(workspace,'local-runs/'+identifier))
        if operation=='forget':
            if result.get('removed') is not True:
                raise HTTPException(409,'Run was not removed')
            return redirect(workspace_path(workspace,'local-runs'))
        if result.get('status') not in {'CANCEL_REQUESTED','CANCELLED','SUCCEEDED','FAILED','RECONCILIATION_REQUIRED'}:
            bad_core()
        return redirect(workspace_path(workspace,'local-runs/'+identifier))

    # Fixed productivity tasks share the local context pipeline, never a hosted model.
    task_titles={'research':'Research','coding':'Coding','documents':'Documents','data':'Data analysis','creative':'Creative'}

    @app.get('/app/workspaces/{workspace_id}/tasks/{task}')
    async def productivity_task(request: Request,workspace_id: UUID,task: str):
        if task not in task_titles:
            raise HTTPException(404,'Task unavailable')
        _,row=await access(request,workspace_id)
        if row['role']=='viewer':
            return ui(request,task_titles[task],'<p>A writable workspace is required.</p>',row=row)
        library=link(workspace_path(workspace_id,'library/artifact'),'Artifacts and projects')
        if task=='data':
            library+=action(request, workspace_path(workspace_id,'tasks/data/profile'),
                importer(workspace_id,'data_csv')+area('CSV with headers (250 rows, 12 columns, 16 KiB)','data_csv',16384),
                'Compute column statistics without inference')
        if not enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            return ui(request,task_titles[task],library+'<p>Local inference is disabled. Edit and save a private artifact below.</p>'
                      +asset_editor(request,str(workspace_id),'artifact',studio=task),row=row)
        fields=importer(workspace_id)+area('Task or question','prompt',4000)+input_box('Maximum output tokens','max_tokens',512,kind='number',min_value=1,max_value=512)
        if task=='coding':
            fields+=('<details data-code-excerpt><summary>Repository excerpt</summary>'
                     '<p>Paste only authorized code. Remove credentials before adding it to the objective.</p>'
                     '<label>Repository-relative path<input maxlength="160"></label>'
                     '<label>First line<input inputmode="numeric" maxlength="6" value="1"></label>'
                     '<label>Source excerpt<textarea maxlength="4000" spellcheck="false"></textarea></label>'
                     '<button type="button" disabled>Add numbered excerpt</button><output role="status"></output></details>')
        if task=='data':
            fields+=importer(workspace_id,'data_csv')+area('CSV with headers (up to 250 rows, 12 columns, 16 KiB)','data_csv',16384)
        elif enabled('PYTHON_SEMANTIC_KNOWLEDGE_ENABLED') and not offline_available():
            fields+='<fieldset><legend>Optional local context</legend><label><input type="checkbox" name="documents" value="yes">Retrieve visible documents</label><label><input type="checkbox" name="memories" value="yes">Use visible saved memories</label></fieldset>'
        if task=="research":
            fields+=('<fieldset><legend>Optional public citation</legend>'
                +select("Metadata provider","registry",("Disabled","Crossref","DataCite"))
                +'<label>Public DOI<input name="doi" maxlength="173"></label>'
                '<label><input type="checkbox" name="lookup" value="yes">Authorize the answer agent to send only this DOI once to the selected provider. Local collaborators may read the metadata.</label>'
                '<p>Requires operator activation. Clear private document and memory selections for public lookups.</p></fieldset>')
        return ui(request,task_titles[task],library+'<p>Local model. No code execution, automatic publishing or stored chat history.</p>' +action(request,workspace_path(workspace_id,'tasks/'+task),fields,'Run local task'),row=row)

    @app.post('/app/workspaces/{workspace_id}/tasks/data/profile')
    async def table_summary(request: Request, workspace_id: UUID):
        values=await read_form(request,max_bytes=96*1024)
        grouping=set(values)=={'data_csv','group_by','measure','actor'}
        if not grouping and set(values)!={'data_csv'}:
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Writable workspace required')
        if grouping and values['actor']!=str(session.user_id):
            raise HTTPException(403,'Account changed')
        source=text(values['data_csv'],16384)
        profile=record(await invoke(session,'POST','/v1/library',{
            'workspace_id':str(workspace_id),'operation':'profile_csv','csv':source}))
        content=table_profile_view(source,profile)
        names=[column['name'] for column in profile['columns']]
        by=choice(values['group_by'],names) if grouping else names[0]
        measure=choice(values['measure'],names) if grouping else names[-1]
        content+=action(request,workspace_path(workspace_id,'tasks/data/profile'),
            hidden('actor',str(session.user_id))+hidden('data_csv',source)
            +select('Group by','group_by',names,by)+select('Measure','measure',names,measure),
            'Compute grouped statistics without a model')
        if grouping:
            from local_tasks import grouped_csv
            result=record(await invoke(session,'POST','/v1/library',{
                'workspace_id':str(workspace_id),'operation':'group_csv','csv':source,
                'group_by':by,'measure':measure}))
            expected=grouped_csv(source,by,measure)
            if json.dumps(result,sort_keys=True,allow_nan=False)!=json.dumps(expected.model_dump(exclude_none=True),sort_keys=True):
                bad_core()
            content+=(f'<table><caption>{e(measure)} by {e(by)}</caption><thead><tr><th>Group</th>'
                      '<th>Numeric</th><th>Missing</th><th>Other</th><th>Sum</th><th>Mean</th>'
                      '<th>Median</th><th>Min</th><th>Max</th></tr></thead><tbody>')
            for g in expected.groups:
                label=e(g.label) if g.label else '<em>Missing</em>'
                content+=f'<tr><th scope="row">{label}</th>'+''.join(
                    '<td>'+e(str(v) if v is not None else '—')+'</td>'
                    for v in (g.numeric,g.missing,g.other,g.total,g.mean,g.median,g.minimum,g.maximum))+'</tr>'
            content+='</tbody></table>'
        if len(source)<=12000:
            content+=asset_editor(request,str(workspace_id),'artifact',studio='data',draft=source)
        return ui(request,'Data analysis',content+link(workspace_path(workspace_id,'tasks/data'),'Analyze another table'),row=row)

    @app.post('/app/workspaces/{workspace_id}/tasks/{task}')
    async def productivity_submit(request: Request,workspace_id: UUID,task: str):
        if task not in task_titles or not enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            raise HTTPException(404,'Task unavailable')
        values=await read_form(request,max_bytes=96*1024)
        grant=None
        if task=="research":
            provider=choice(values.pop("registry","Disabled"),("Disabled","Crossref","DataCite"))
            doi=values.pop("doi","").strip()
            lookup=values.pop("lookup",None)
            if provider!="Disabled" or doi or lookup is not None:
                if (not doi or lookup!="yes" or provider=="Disabled" or "documents" in values or "memories" in values):
                    invalid()
                grant={"tool":"datacite_record" if provider=="DataCite" else "crossref_work",
                       "agent":"answer","doi":text(doi,173),"consent":True}
        required={'prompt','max_tokens'}|({'data_csv'} if task=='data' else set())
        if not required<=set(values) or set(values)-required-({'documents','memories'} if task!='data' else set()):
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        context={key for key in ('documents','memories') if key in values}
        if any(values[key]!='yes' for key in context):
            invalid()
        maximum=integer(values['max_tokens'],1,512)
        body={'operation':'direct','workspace_id':str(workspace_id),'mode':'chat','task':task,
              'prompt':text(values['prompt'],4000),
              'max_output':maximum,'use_documents':'documents' in context,'use_memories':'memories' in context}
        if task=='data':
            body['data_csv']=text(values['data_csv'],16384)
        if grant:
            body["grant"]=grant
        reply=record(await invoke(session,'POST','/internal/local/command',body))
        result=record(reply.get('result'))
        if (result.get('model')!='thinkframe-local' or result.get('cost_status')!='local_no_provider_charge'
                or not isinstance(result.get('text'),str) or not 1<=len(result['text'].encode())<=32768
                or type(result.get('completion_tokens')) is not int or not 1<=result['completion_tokens']<=maximum):
            bad_core()
        content=''
        if grant:
            activity=record(reply.get("tool_activity"))
            info=record(activity.get("data"))
            if (activity.get("agent")!="answer" or activity.get("tool")!=grant["tool"]
                    or info.get("doi")!=grant["doi"] or not isinstance(info.get("title"),str)
                    or not re.fullmatch(r"[a-f0-9]{64}",str(info.get("snapshot","")))):
                bad_core()
            content+="<h2>"+e(provider)+" record</h2><p>"+e(info["title"])+"</p><p>"
            content+=" · ".join(e(info[k]) for k in ("authors","publisher","year","doi") if k in info)+"</p>"
            content+="<details><summary>Metadata digest</summary><code>"+e(info["snapshot"])+"</code></details>"
        elif reply.get("tool_activity") is not None:
            bad_core()
        if task=='data':
            content+=table_profile_view(body['data_csv'],record(reply.get('data_profile')))
        elif reply.get('data_profile') is not None:
            bad_core()
        refs=[]
        for ref in rows(reply.get('documents'),4):
            if 'documents' not in context or not re.fullmatch(r'[0-9a-f]{64}',str(ref.get('revision',''))) or type(ref.get('ordinal')) is not int or not 0<=ref['ordinal']<=511:
                bad_core()
            refs.append('Document '+e(uid(ref.get('document_id'),upstream=True))+' · revision '+e(ref['revision'])+' · excerpt '+e(ref['ordinal']))
        memories=reply.get('memory_ids')
        if not isinstance(memories,list) or len(memories)>2 or (memories and 'memories' not in context):
            bad_core()
        refs.extend('Memory '+e(uid(identifier,upstream=True)) for identifier in memories)
        content+='<h2>Local model response</h2><pre>'+e(result['text'])+'</pre><p>Output tokens: '+e(result['completion_tokens'])+' · No hosted provider charge</p>'
        if refs:
            content+='<h2>Retrieved references</h2>'+listing(refs)
        if result.get('incomplete_tasks'):
            content += '<p role="status">Some specialist assignments could not be completed.</p>'
        download = 'data:text/plain;charset=utf-8,' + quote(result['text'], safe='')
        content += '<p><a download="thinkframe-output.txt" href="' + e(download) + '">Download text</a></p>'
        content+=link(workspace_path(workspace_id,'library/artifact'),'Artifacts and projects')
        content+='<h2>Save a private artifact</h2>'
        content+=asset_editor(request,str(workspace_id),'artifact',studio=task,draft=result['text'])
        return ui(request,task_titles[task],content+link(workspace_path(workspace_id,'tasks/'+task),'New task'),row=row)

    @app.get('/app/workspaces/{workspace_id}/integrations')
    async def integrations_page(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        content=await connector_summary(request,session,workspace_id)
        content+='<h2>Google Gemini</h2>'+link(workspace_path(workspace,'ai-settings'),'Manage Gemini connection')
        content+='<h2>Local inference</h2>'
        if enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED') and row['role']!='viewer':
            try:
                result=record(await invoke(session,'GET',query('/v1/local/status',workspace_id=workspace,fresh='true')))
                if (result.get('workspace_id')!=workspace or result.get('model')!='thinkframe-local'
                    or result.get('privacy')!='local_only' or result.get('state') not in {'disabled','ready','unavailable'}):
                    bad_core()
                content+='<p>Listener: '+e(result['state'])+'</p><p>Readiness is not proof of model generation or worker health.</p>'
            except HTTPException:
                content+='<p>Local health unavailable.</p>'
            content+=link(workspace_path(workspace,'local-ai'),'Open local AI')
        else:
            content+='<p>Local inference disabled or unavailable for this role.</p>'
        content+='<h2>Local tool workflows</h2>'
        content+=link(workspace_path(workspace,'workflows'),'Manage workflows') if workflows_enabled() else '<p>Disabled.</p>'
        content+='<h2>Document sharing approvals</h2>'
        content+=link(workspace_path(workspace,'approvals'),'Manage approvals') if enabled('THINKFRAME_APPROVALS_ENABLED') else '<p>Disabled.</p>'
        return ui(request,'Integrations',content,row=row)

    def direct_local_form(request, workspace_id, *, team_only=False):
        fields = hidden('mode','team') if team_only else select('Execution mode','mode',('chat','team'),'chat')
        fields += area('Agent task' if team_only else 'Prompt or agent task','prompt',2000 if team_only else 8000)
        fields += input_box('Maximum output tokens','max_tokens',256,kind='number',min_value=1,max_value=512)
        fields += '<p>Team mode accepts up to 2,000 UTF-8 bytes and lets ThinkFrame decide whether to delegate specialist tasks. Context-assisted runs are not saved.</p>'
        if enabled('PYTHON_SEMANTIC_KNOWLEDGE_ENABLED') and not offline_available():
            fields += '<fieldset><legend>Optional local context</legend><label><input type="checkbox" name="documents" value="yes">Retrieve visible document excerpts</label><label><input type="checkbox" name="memories" value="yes">Use visible saved preferences</label><p>Selected context stays with the configured local model. It is not sent to Gemini.</p></fieldset>'
        return action(request,workspace_path(workspace_id,'local-ai'),fields,'Run local team' if team_only else 'Run local model')

    @app.get('/app/workspaces/{workspace_id}/agent-teams')
    async def agent_teams(request: Request, workspace_id: UUID):
        _,row=await access(request,workspace_id)
        content='<p>Choose an explicitly configured execution mode. Local and Gemini plans are separate; neither is an automatic fallback.</p>'
        if row['role']=='viewer':
            return ui(request,'Agent teams',content+'<p>A writable workspace is required to start a team.</p>',row=row)
        content+=link(workspace_path(workspace_id,'library/agent'),'Edit team presets')
        if gemini_chat_enabled():
            content+='<h2>Gemini teams</h2><p>Each draft, review and finalization stage requires its own consent and verified-cost prerequisite.</p>'
            content+=link(workspace_path(workspace_id,'gemini-agents'),'Open saved Gemini plans')
        if enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            content+='<h2>Local teams</h2><p>Run a bounded team on the local model. No hosted provider is called.</p>'
            content+=direct_local_form(request,workspace_id,team_only=True)
            if durable_local_available():
                path=workspace_path(workspace_id,'local-runs')
                content+='<h3>Save a durable team run</h3>'+local_run_form(request,path,team_only=True)
                content+='<p>'+link(path,'Open saved local runs')+'</p>'
        if offline_available():
            content+='<p>'+link(workspace_path(workspace_id,'agents'),'Open disposable agent definitions')+'</p>'
        if not (gemini_chat_enabled() or enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED') or offline_available()):
            content+='<p role="status">No team execution mode is enabled.</p>'
        return ui(request,'Agent teams',content,row=row)

    def live_chat(request,workspace_id,session):
        content=""
        if invoke_local_stream is not None and not offline_available():
            path=workspace_path(workspace_id,'local-ai/stream')
            content += '<section data-local-token-stream="'+e(str(workspace_id))+'"><h2>Live local chat</h2><p>Text only. Messages are not saved in history. Cancel ends the connection, and incomplete output is discarded.</p>'
            inputs=hidden("actor",str(session.user_id))+hidden("request_id",str(uuid4()))
            inputs+=area("Message","prompt",8000)+importer(workspace_id)
            inputs+=input_box("Final output token limit","max_tokens",256,kind="number",min_value=1,max_value=512)
            inputs+='<label><input type="checkbox" name="adaptive" value="yes" checked>Allow local planning and specialists for complex messages (up to 768 additional output tokens)</label>'
            content+=action(request,path,inputs,"Start live response")
            content += '<p data-local-status role="status">Ready.</p><pre data-local-output></pre><button type="button" data-local-cancel disabled>Cancel streaming</button><noscript>Live output requires JavaScript; open Local AI for a standard request.</noscript></section>'
        return content

    @app.get('/app/workspaces/{workspace_id}/local-ai')
    async def local_ai(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        content = '<p role="status">Local inference is not enabled.</p>'
        if enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            content = '<p>Uses the configured local model only. Nothing is sent to a hosted provider by this operation.</p>'
            if row['role'] != 'viewer':
                content += route_controls(request,workspace_id)+direct_local_form(request,workspace_id)
                content+=live_chat(request,workspace_id,session)
        if durable_local_available():
            content += '<p>'+link(workspace_path(workspace_id,'local-runs'),'Open saved local AI and team runs')+'</p>'
        return ui(request,'Local AI',content,row=row)

    @app.post('/app/workspaces/{workspace_id}/local-ai/stream')
    async def local_ai_stream(request: Request,workspace_id: UUID):
        if invoke_local_stream is None or not enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED') or offline_available():
            raise HTTPException(404,'Local stream unavailable')
        if request.query_params:
            invalid()
        values=await read_form(request,max_bytes=32*1024)
        adaptive=choice(values.pop('adaptive','no'),('yes','no'))=='yes'
        exact(values,'actor','request_id','prompt','max_tokens')
        session,row=await access(request,workspace_id)
        if values['actor']!=str(session.user_id) or row['role']=='viewer':
            raise HTTPException(403,'Local inference not permitted')
        return await invoke_local_stream(request,session,{'workspace_id':str(workspace_id),'adaptive':adaptive,
            'request_id':uid(values['request_id']),'messages':[{'role':'user','content':text(values['prompt'],8000)}],
            'max_output_tokens':integer(values['max_tokens'],1,512)})

    @app.post('/app/workspaces/{workspace_id}/local-ai')
    async def local_ai_submit(request: Request, workspace_id: UUID):
        if not enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED'):
            raise HTTPException(404,'Local inference disabled')
        values = await read_form(request,max_bytes=32*1024)
        if not {'prompt','max_tokens'} <= set(values) or set(values)-{'prompt','max_tokens','documents','memories','mode'}:
            invalid()
        mode=choice(values.get('mode','chat'),('chat','team'))
        context = {key for key in ('documents','memories') if key in values}
        if any(values[key] != 'yes' for key in context):
            invalid()
        if context and (not enabled('PYTHON_SEMANTIC_KNOWLEDGE_ENABLED') or offline_available()):
            raise HTTPException(404,'Semantic context disabled')
        session,row = await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Local inference not permitted')
        maximum=integer(values['max_tokens'],1,512)
        body = {'operation':'direct','workspace_id':str(workspace_id),'mode':mode,
            'prompt':text(values['prompt'],2000 if mode=='team' else 8000),'max_output':maximum,
            'use_documents':'documents' in context,'use_memories':'memories' in context}
        reply = record(await invoke(session,'POST','/internal/local/command',body))
        result = record(reply.get('result'))
        sources = ''
        if context or mode=='team':
            refs = []
            for ref in rows(reply.get('documents'),4):
                document = uid(ref.get('document_id'),upstream=True)
                revision, ordinal = ref.get('revision'), ref.get('ordinal')
                if (not isinstance(revision,str) or not re.fullmatch(r'[0-9a-f]{64}',revision)
                        or type(ordinal) is not int or not 0<=ordinal<=511 or 'documents' not in context):
                    bad_core()
                refs.append('Document '+e(document)+' · revision '+e(revision)+' · excerpt '+e(ordinal))
            memories = reply.get('memory_ids')
            if not isinstance(memories,list) or len(memories)>2 or (memories and 'memories' not in context):
                bad_core()
            refs.extend('Memory '+e(uid(identifier,upstream=True)) for identifier in memories)
            sources = '<h2>Local context references</h2>'+listing(refs)
        elif reply.get('documents') != [] or reply.get('memory_ids') != []:
            bad_core()
        if (result.get('model')!='thinkframe-local' or result.get('cost_status')!='local_no_provider_charge'
            or result.get('finish_reason') not in {'stop','length'} or not isinstance(result.get('text'),str)
            or len(result['text'].encode())>32768 or type(result.get('completion_tokens')) is not int
            or not 1<=result['completion_tokens']<=maximum):
            bad_core()
        stages=''
        if mode == 'team' or 'steps' in result:
            steps = rows(result.get('steps'), 4 if result.get('structured') is True else 3)
            if not steps or any(
                step.get('role') not in {'chat', 'draft', 'review', 'finalize', 'analyze', 'outline', 'critique', 'compose'}
                or not isinstance(step.get('text'), str) or len(step['text'].encode()) > 1800
                for step in steps
            ):
                bad_core()
            if type(result.get('total_completion_tokens')) is not int or not 1 <= result['total_completion_tokens'] <= 1280:
                bad_core()
            stages = '<h2>Agent activity</h2>' + listing(
                [e(step['role']) + '<pre>' + e(step['text']) + '</pre>' for step in steps]
            )
            if result.get('incomplete_tasks'):
                stages += '<p role="status">Some specialist assignments could not be completed.</p>'
            stages += '<p>Recorded output tokens: ' + e(result['total_completion_tokens']) + '</p>'
        return ui(request,'Local AI response','<pre>'+e(result['text'])+'</pre><p>Output tokens: '+e(result['completion_tokens'])+' · No hosted provider charge</p>'+stages+sources+link(workspace_path(workspace_id,'local-ai'),'New local request'),row=row)

    @app.get('/app/workspaces/{workspace_id}/approvals')
    async def approval_page(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        if not enabled('THINKFRAME_APPROVALS_ENABLED'):
            return ui(request,'Approvals','<p role="status">Approvals are disabled.</p>',row=row)
        workspace=str(workspace_id)
        path=workspace_path(workspace,'approvals')
        if row['workspaces']['kind']!='organization':
            return ui(request,'Approvals','<p>Independent review requires an organization workspace.</p>',row=row)
        records=rows(await invoke(session,'POST','/v1/approvals',{'operation':'list','workspace_id':workspace},array=True),50)
        content='<p>Share an existing private document with this organization only after another active owner or administrator approves the exact content. Reviewers see document metadata and the content digest, not the private text. The requester must explicitly publish after approval.</p>'
        if row['role']!='viewer':
            if enabled("THINKFRAME_ARTIFACT_DELIVERY") and enabled("THINKFRAME_LOCAL_INFERENCE_ENABLED"):
                content+=link(workspace_path(workspace,'library/artifact/delivery'),'Artifact delivery approvals')
            content+=action(request,path+'/request',hidden('id',str(uuid4()))+input_box('Your private document ID' ,'document_id',limit=36)+confirm('I consent to sharing this document with workspace members after approval'),'Request sharing approval')
        items=[]
        for item in records:
            item=bound(item,workspace)
            digest=item.get('content_digest')
            if item.get('action')!='share_document' or not isinstance(digest,str) or not re.fullmatch(r'[0-9a-f]{64}',digest) or item.get('state') not in {'pending','approved','rejected','revoked','executed','expired'}:
                bad_core()
            owner=uid(item.get('requester_id'),upstream=True)==str(session.user_id)
            fields=hidden('id',item['id'])+hidden('digest',digest)
            detail='<strong>'+e(item.get('title'))+'</strong> · '+e(item['state'])+'<p>Document: '+e(uid(item.get('document_id'),upstream=True))+'</p><p>Exact content digest: <code>'+e(digest)+'</code></p>'
            if item['state']=='pending' and not owner and row['role'] in {'owner','admin'}:
                detail+=action(request,path+'/approve',fields+confirm('Approve publishing this exact document content'),'Approve')
                detail+=action(request,path+'/reject',fields+confirm('Reject this request'),'Reject')
            if owner and item['state'] in {'pending','approved'}:
                detail+=action(request,path+'/revoke',fields+confirm('Revoke this request'),'Revoke')
            if owner and item['state']=='approved':
                detail+=action(request,path+'/execute',fields+confirm('Publish this approved content to workspace members'),'Publish document')
            items.append(detail)
        return ui(request,'Approvals',content+'<h2>Approval history</h2>'+listing(items),row=row)

    @app.post('/app/workspaces/{workspace_id}/approvals/{operation}')
    async def approval_action(request: Request,workspace_id: UUID,operation: str):
        if not enabled('THINKFRAME_APPROVALS_ENABLED'):
            raise HTTPException(404,'Approvals disabled')
        operation=choice(operation,('request','approve','reject','revoke','execute'))
        values=await read_form(request)
        session,row=await access(request,workspace_id)
        if row['workspaces']['kind']!='organization' or row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        exact(values,'id','confirm','document_id' if operation=='request' else 'digest')
        if values['confirm']!='yes':
            invalid()
        workspace,identifier=str(workspace_id),uid(values['id'])
        payload={'operation':operation,'workspace_id':workspace,'id':identifier}
        if operation=='request':
            payload['document_id']=uid(values['document_id'])
        else:
            if not re.fullmatch(r'[0-9a-f]{64}',values['digest']):
                invalid()
            payload['content_digest']=values['digest']
        result=bound(await invoke(session,'POST','/v1/approvals',payload),workspace,identifier)
        if result.get('action')!='share_document':
            bad_core()
        return redirect(workspace_path(workspace,'approvals'))

    def resource_report(value,workspace,actor,root):
        view=record(value)
        if ((view.get('workspace_id'),view.get('actor_id'),view.get('root_id'))!=(workspace,actor,root)
                or type(view.get('budget_revision')) is not int or not 0<=view['budget_revision']<=64
                or not isinstance(view.get('budget_digest'),str) or not re.fullmatch(r'[a-f0-9]{64}',view['budget_digest'])
                or view.get('graph_digest') is not None and (not isinstance(view['graph_digest'],str)
                    or not re.fullmatch(r'[a-f0-9]{64}',view['graph_digest']))
                or view.get('history_scope')!='retained_records' or view.get('hardware_utilization') is not None
                or view.get('hardware_utilization_status')!='not_reported' or type(view.get('media_history_uncertain')) is not bool):
            bad_core()
        limits=rows(view.get('limits'),24);totals=rows(view.get('totals'),64);records=rows(view.get('records'),512)
        units={'tokens','milliseconds','bytes','operations','slots','effects'}
        bases={'durable_job','database_clock','tokenizer_reservation','provider_usage','provider_lifecycle','compute_lease',
               'worker_monotonic_clock','workflow_receipt','private_artifact','execution_ceiling'}
        if (type(view.get('records_total')) is not int or view['records_total']<0
                or len(records)!=min(512,view['records_total'])
                or type(view.get('records_truncated')) is not bool
                or view['records_truncated']!=(view['records_total']>len(records))):
            bad_core()
        for item in limits+totals+records:
            if (item.get('unit') not in units or not isinstance(item.get('resource'),str)
                    or not re.fullmatch(r'[a-z_]{1,64}',item['resource'])):
                bad_core()
        for item in limits:
            if (any(type(item.get(key)) is not int or item[key]<0 for key in ('ceiling','reserved','remaining','overcommitted'))
                    or item['remaining']!=max(0,item['ceiling']-item['reserved'])
                    or item['overcommitted']!=max(0,item['reserved']-item['ceiling'])):
                bad_core()
        for item in totals+records:
            if (item.get('basis') not in bases or any(key not in item or item[key] is not None
                    and (type(item[key]) is not int or item[key]<0) for key in ('reserved','observed'))):
                bad_core()
        for item in totals:
            if (type(item.get('records')) is not int or item['records']<1 or type(item.get('unobserved_records')) is not int
                    or not 0<=item['unobserved_records']<=item['records']
                    or (item['observed'] is None)!=(item['records']==item['unobserved_records'])):
                bad_core()
        for item in records:
            uid(item.get('job_id'),upstream=True)
            if (not isinstance(item.get('key'),str) or not isinstance(item.get('node'),str)
                    or any(item.get(key) is not None and (type(item[key]) is not int or item[key]<0) for key in ('attempt','fence'))
                    or item.get('receipt_digest') is not None and (not isinstance(item['receipt_digest'],str)
                        or not re.fullmatch(r'[a-f0-9]{64}',item['receipt_digest']))):
                bad_core()
        if (len({(item['resource'],item['unit']) for item in limits})!=len(limits)
                or len({(item['resource'],item['unit'],item['basis']) for item in totals})!=len(totals)
                or len({item['key'] for item in records})!=len(records)
                or view['records_total']!=sum(item['records'] for item in totals)):
            bad_core()
        return view

    def resource_amount(value,unit):
        if value is None:
            return 'Not reported'
        seconds=(' ('+str(value//1000)+('.'+str(value%1000).rjust(3,'0').rstrip('0') if value%1000 else '')+' seconds)') if unit=='milliseconds' else ''
        return str(value)+' '+unit+seconds

    def resource_content(request,path,view,allow_edit,draft=None):
        content='<p>Reserved capacity, process-slot occupancy, observed durations and independently reported provider usage use separate units. Missing observations remain unavailable. Hardware utilization is not reported by this ledger.</p>'
        content+='<p>Objective: '+e(view['root_id'])+' · Observed: '+e(view['observed_at'])+' · Budget revision: '+e(view['budget_revision'])+'</p>'
        if view['media_history_uncertain']:
            content+='<p>Retained media history contains unresolved accounting. Some historical usage cannot yet be established; its resource holds remain in force.</p>'
        content+='<details><summary>Graph and budget identity</summary><p>'+e(view.get('graph_digest') or 'Graph not bound')+'</p><p>'+e(view['budget_digest'])+'</p></details>'
        content+=link(path,'Read current resources')
        content+='<h2>Root ceilings and retained reservations</h2><table><thead><tr><th>Resource</th><th>Ceiling</th><th>Reserved</th><th>Remaining</th><th>Overcommitted</th></tr></thead><tbody>'
        for item in view['limits']:
            content+='<tr><th scope="row">'+e(item['resource'].replace('_',' '))+'</th>'+''.join('<td>'+e(resource_amount(item[key],item['unit']))+'</td>' for key in ('ceiling','reserved','remaining','overcommitted'))+'</tr>'
        content+='</tbody></table>'
        available={item['resource']:item for item in view['limits']}
        if allow_edit and view['budget_revision']<64 and all(resource in available and available[resource]['unit']==('milliseconds' if scale==1000 else unit)
                and available[resource]['ceiling']%scale==0 for _,resource,_,unit,scale,_,_ in ROOT_RESOURCE_FIELDS):
            fields=(hidden('actor_id',view['actor_id'])+hidden('root_id',view['root_id'])
                +hidden('expected_revision',view['budget_revision'])+hidden('expected_digest',view['budget_digest']))
            content+='<h2>Review a resource budget revision</h2><p>These ceilings govern this objective. Execution and context transfer retain their own exact authorizations. The backend rejects stale revisions, changed reservations and ceilings below outstanding holds.</p>'
            if draft is None:
                fields+=hidden('action','review')
                for key,resource,label,unit,scale,minimum,maximum in ROOT_RESOURCE_FIELDS:
                    fields+=input_box(label+' ('+unit+')',key,available[resource]['ceiling']//scale,kind='number',min_value=minimum,max_value=maximum)
                content+=action(request,path,fields,'Review exact proposed ceilings')
            else:
                content+='<table><thead><tr><th>Resource</th><th>Current</th><th>Proposed</th></tr></thead><tbody>'
                fields+=hidden('action','configure')
                for key,resource,label,unit,scale,_,_ in ROOT_RESOURCE_FIELDS:
                    content+='<tr><th scope="row">'+e(label)+'</th><td>'+e(str(available[resource]['ceiling']//scale)+' '+unit)+'</td><td>'+e(str(draft[key])+' '+unit)+'</td></tr>'
                    fields+=hidden(key,draft[key])
                content+='</tbody></table>'
                fields+=confirm('Apply these exact seven ceilings to this objective, using the displayed budget revision and reservation digest')
                content+=action(request,path,fields,'Confirm resource budget revision')+link(path,'Change proposed ceilings')
        elif view['budget_revision']>=64:
            content+='<p>The retained budget revision limit has been reached. Reporting remains available.</p>'
        content+='<h2>Usage by evidence source</h2><p>Totals cover retained records. Partial observations include only observed records and retain their missing-record count.</p><table><thead><tr><th>Resource</th><th>Evidence basis</th><th>Reserved</th><th>Observed</th><th>Unobserved records</th></tr></thead><tbody>'
        for item in view['totals']:
            content+='<tr><th scope="row">'+e(item['resource'].replace('_',' '))+'</th><td>'+e(item['basis'].replace('_',' '))+'</td><td>'+e(resource_amount(item['reserved'],item['unit']))+'</td><td>'+e(resource_amount(item['observed'],item['unit']))+'</td><td>'+e(str(item['unobserved_records'])+' of '+str(item['records']))+'</td></tr>'
        content+='</tbody></table>'
        if not view['totals']:
            content+='<p>No retained resource records were reported.</p>'
        content+='<details><summary>Attribution records ('+e(len(view['records']))+' of '+e(view['records_total'])+')</summary>'
        if view['records_truncated']:
            content+='<p>Details are bounded to 512 records. Totals include all retained records.</p>'
        content+='<p>Evidence digests identify the measured prompt, registered compute route or independently verified provider cost receipt according to each record’s basis.</p>'
        content+='<table><thead><tr><th>Node / job</th><th>Resource / basis</th><th>Reserved</th><th>Observed</th><th>State / attempt / fence</th><th>Device</th><th>Evidence digest</th></tr></thead><tbody>'
        for item in view['records']:
            content+='<tr><th scope="row">'+e(item['node'])+'<br>'+e(item['job_id'])+'</th><td>'+e(item['resource'].replace('_',' ')+' · '+item['basis'].replace('_',' '))+'</td>'
            content+=''.join('<td>'+e(resource_amount(item[key],item['unit']))+'</td>' for key in ('reserved','observed'))
            content+='<td>'+e(str(item.get('state','Not reported'))+' · '+str(item['attempt'] if item.get('attempt') is not None else 'Not reported')+' · '+str(item['fence'] if item.get('fence') is not None else 'Not reported'))+'</td><td>'+e(item.get('device') or 'Not reported')+'</td><td>'+e(item.get('receipt_digest') or 'Not reported')+'</td></tr>'
        return content+'</tbody></table></details>'

    @app.get('/app/workspaces/{workspace_id}/intelligence/{root_id}/resources')
    async def root_resource_page(request:Request,workspace_id:UUID,root_id:UUID):
        session,row=await access(request,workspace_id)
        workspace,root,actor=str(workspace_id),str(root_id),str(session.user_id)
        result=resource_report(await invoke(session,'POST','/v1/workflows',{
            'operation':'root_resources','action':'read','workspace_id':workspace,'root_id':root}),workspace,actor,root)
        path=workspace_path(workspace,'intelligence/'+root+'/resources')
        return ui(request,'Objective resources',resource_content(request,path,result,row['role']!='viewer'),row=row)

    @app.post('/app/workspaces/{workspace_id}/intelligence/{root_id}/resources')
    async def root_resource_change(request:Request,workspace_id:UUID,root_id:UUID):
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Read-only workspace role')
        workspace,root,actor=str(workspace_id),str(root_id),str(session.user_id)
        values=await read_form(request,max_bytes=8192)
        stage=choice(values.get('action'),('review','configure'))
        exact(values,'action','actor_id','root_id','expected_revision','expected_digest',*(field[0] for field in ROOT_RESOURCE_FIELDS),*(('confirm',) if stage=='configure' else ()))
        if uid(values['actor_id'])!=actor or uid(values['root_id'])!=root:
            raise HTTPException(403,'Resource review belongs to a different objective or user')
        if (not values['expected_revision'].isdigit() or not 0<=int(values['expected_revision'])<=63
                or not re.fullmatch(r'[a-f0-9]{64}',values['expected_digest'])
                or stage=='configure' and values['confirm']!='yes'):
            invalid()
        limits={}
        for key,_,_,_,_,minimum,maximum in ROOT_RESOURCE_FIELDS:
            if not values[key].isdigit() or not minimum<=int(values[key])<=maximum:
                invalid()
            limits[key]=int(values[key])
        command={'operation':'root_resources','action':'read' if stage=='review' else 'configure','workspace_id':workspace,'root_id':root}
        if stage=='configure':
            command.update(expected_revision=int(values['expected_revision']),expected_digest=values['expected_digest'],limits=limits,consent=True)
        path=workspace_path(workspace,'intelligence/'+root+'/resources')
        try:
            result=resource_report(await invoke(session,'POST','/v1/workflows',command),workspace,actor,root)
            if stage=='configure' and (result['budget_revision']!=command['expected_revision']+1 or any(
                    not any(item['resource']==resource and item['unit']==('milliseconds' if scale==1000 else unit)
                        and item['ceiling']==limits[key]*scale for item in result['limits']) for key,resource,_,unit,scale,_,_ in ROOT_RESOURCE_FIELDS)):
                bad_core()
        except HTTPException:
            return ui(request,'Objective resources','<p>Resource operation is unconfirmed or reservations changed. Read current resources before another change; no retry was sent.</p>'+link(path,'Read current resources'),row=row)
        notice=('<p>Resource budget revision confirmed. Reservations and remaining capacity are refreshed. Existing operation reviews may need renewal.</p>' if stage=='configure'
            else '<p>Review these exact proposed ceilings against the freshly read reservations before confirming.</p>')
        if stage=='review' and (result['budget_revision']!=int(values['expected_revision']) or result['budget_digest']!=values['expected_digest']):
            notice+='<p>Budget state changed since editing. The confirmation below binds the current displayed revision and reservations.</p>'
        return ui(request,'Objective resources',notice+resource_content(request,path,result,True,limits if stage=='review' else None),row=row)

    def gemini_chat_enabled():
        return enabled('THINKFRAME_GEMINI_CHAT_ENABLED') and enabled('PYTHON_GEMINI_BYOK_ENABLED') and not enabled('PYTHON_OFFLINE_EXECUTION_ENABLED')

    def adaptive_proposal(value,workspace,actor,root):
        item=record(value)
        uid(item.get('id'),upstream=True)
        if ((item.get('workspace_id'),item.get('actor_id'),item.get('root_id'))!=(workspace,actor,root)
                or type(item.get('previous_revision')) is not int or not 1<=item['previous_revision']<=7
                or item.get('revision')!=item['previous_revision']+1
                or any(not isinstance(item.get(key),str) or not re.fullmatch(r'[a-f0-9]{64}',item[key])
                    for key in ('digest','previous_graph_digest','new_graph_digest','observation_digest'))
                or item.get('status') not in ('review_required','accepted','erased','expired','superseded','observation_changed','rejected')
                or not isinstance(item.get('authorization_state'),dict) or item['authorization_state'].get('plan_only') is not True
                or item['status']=='review_required' and not isinstance(item.get('plan'),dict)):
            bad_core()
        return item

    def adaptation_report(value,workspace,actor,root):
        view=bound(value,workspace,root)
        if (view.get('actor_id')!=actor or view.get('operation')!='graph_adaptation'
                or type(view.get('graph_revision')) is not int or not 1<=view['graph_revision']<=8
                or not isinstance(view.get('graph_digest'),str) or not re.fullmatch(r'[a-f0-9]{64}',view['graph_digest'])):
            bad_core()
        proposals=rows(view.get('proposals'),16);rows(view.get('history'),8)
        for proposal in proposals:
            adaptive_proposal(proposal,workspace,actor,root)
        if len({item['id'] for item in proposals})!=len(proposals):
            bad_core()
        if view.get('state')=='bound':
            observed=record(view.get('observation'));plan=record(view.get('plan'))
            tasks=rows(plan.get('tasks'),15);nodes=rows(observed.get('nodes'),15)
            if (not 2<=len(tasks)<=15 or len(tasks)!=len(nodes)
                    or observed.get('graph_revision')!=view['graph_revision'] or observed.get('graph_digest')!=view['graph_digest']
                    or not isinstance(observed.get('digest'),str) or not re.fullmatch(r'[a-f0-9]{64}',observed['digest'])
                    or not isinstance(observed.get('activation_blockers'),list)
                    or any(not isinstance(item,str) for item in observed['activation_blockers'])):
                bad_core()
        return view

    def adaptation_content(request,path,view):
        root=view['id']
        content='<h2>Adaptive plans and immutable history</h2><p>Alternative proposals change plan structure. Acceptance grants no inference, private-context transfer, media processing or external-action permission. New operations retain their independent exact review.</p>'
        content+='<p>State: '+e(view['state'])+' · Graph revision: '+e(view['graph_revision'])+' · Objective: '+e(root)+'</p><p>Current graph: '+e(view['graph_digest'])+'</p>'
        content+=action(request,path,hidden('adaptation_read',root),'Read current adaptation state')+action(request,path,hidden('graph_read',root),'Return to current graph')
        observation=view.get('observation') or {}
        if observation:
            content+='<h3>Current activation blockers</h3>'
            content+=(listing([e(item.replace('_',' ')) for item in observation['activation_blockers']]) if observation['activation_blockers']
                else '<p>No activation blocker was reported in this snapshot. Acceptance rechecks current state.</p>')
            content+='<details><summary>Observed dependencies, attempts, capabilities, budgets and released evidence</summary><pre>'+e(json.dumps(observation,indent=2))+'</pre></details>'
        if view['state']=='bound' and view['graph_revision']<8:
            final_id=view['plan']['tasks'][-1]['id'] if view['plan']['tasks'] else 'finish'
            fields=(hidden('propose_revision','yes')+hidden('id',root)+hidden('actor_id',view['actor_id'])
                +hidden('graph_digest',view['graph_digest'])+'<label>Alternative target<select name="target_node"><option value="">Evaluate complete current graph</option>')
            fields+=''.join('<option value="'+e(node['id'])+'">'+e(node['id']+' · '+('Final synthesis' if node['id']==final_id else node['action']))+'</option>' for node in view['plan']['tasks'])+'</select></label>'
            fields+='<label>Pending interpretation answer for work_1 (optional)<input name="interpretation_answer" maxlength="180"></label>'
            content+=action(request,path,fields,'Propose an alternative or continue a limited final')
        content+='<h3>Retained proposals</h3>'
        if not view['proposals']:
            content+='<p>No retained alternative proposals.</p>'
        for proposal in view['proposals']:
            content+='<article><h4>Revision '+e(proposal['revision'])+' · '+e(proposal['reason'].replace('_',' '))+' · '+e(proposal['status'].replace('_',' '))+'</h4>'
            content+='<p>Proposal: '+e(proposal['id'])+' · Created: '+e(proposal['created_at'])+' · Expires: '+e(proposal['expires_at'])+'</p>'
            content+='<p>Previous graph: '+e(proposal['previous_graph_digest'])+' · Proposed graph: '+e(proposal['new_graph_digest'])+' · Proposal digest: '+e(proposal['digest'])+'</p>'
            content+='<pre>'+e(json.dumps({key:proposal.get(key) for key in ('continuation','proposing_agent','changed_nodes','added_nodes','removed_nodes','dependencies',
                'capability_requirements','replacement_attempts','neural_replacements','alternatives','released_evidence','authorization_state','partial_result')},indent=2))+'</pre>'
            content+='<details><summary>Complete proposed plan</summary>'+('<pre>'+e(json.dumps(proposal['plan'],indent=2))+'</pre>' if proposal.get('plan')
                else '<p>The private plan payload was erased. Its immutable identity remains in history.</p>')+'</details>'
            if (proposal['status']=='review_required' and proposal['previous_revision']==view['graph_revision']
                    and proposal['previous_graph_digest']==view['graph_digest'] and proposal['observation_digest']==observation.get('digest')
                    and observation and not observation['activation_blockers']):
                fields=(hidden('accept_revision','yes')+hidden('id',root)+hidden('actor_id',view['actor_id'])+hidden('graph_digest',view['graph_digest'])
                    +hidden('proposal_id',proposal['id'])+hidden('proposal_digest',proposal['digest'])
                    +hidden('previous_revision',proposal['previous_revision'])+hidden('new_graph_digest',proposal['new_graph_digest'])
                    +confirm('Accept this exact plan revision, proposed graph digest and immutable attempt replacements. Execution permissions remain separate'))
                content+=action(request,path,fields,'Confirm this exact plan revision')
            if proposal['status']=='review_required' and proposal.get('neural_replacements'):
                rejection=(hidden('reject_revision','yes')+hidden('id',root)+hidden('actor_id',view['actor_id'])
                    +hidden('graph_digest',view['graph_digest'])+hidden('proposal_id',proposal['id'])
                    +hidden('proposal_digest',proposal['digest'])+confirm('Reject this exact neural replacement proposal'))
                content+=action(request,path,rejection,'Reject proposal')
            content+='</article>'
        content+='<details><summary>Immutable accepted revision history ('+e(len(view['history']))+')</summary>'
        return content+''.join('<pre>'+e(json.dumps(item,indent=2))+'</pre>' for item in view['history'])+'</details>'

    def objective_intake_controls(request, workspace):
        path = workspace_path(workspace, 'intelligence/objectives')
        identity = str(uuid4())
        draft = str(uuid4())
        return ('<details><summary>Plan an objective</summary>'
                + action(request, path, hidden('op', 'save_tool_draft') + hidden('id', draft)
                         + '<fieldset><legend>Local text tools</legend><label>Task<select name="task">'
                         + '<option value="summary">Counts and SHA-256</option>'
                         + '<option value="summary_optional_sha256">Counts with optional SHA-256</option>'
                         + '<option value="text_stats">Counts</option>'
                         + '<option value="sha256">SHA-256</option><option value="line_diff">Compare lines</option>'
                         + '<option value="revision_report">Revision report (counts and line changes)</option>'
                         + '<option value="revision_report_sha256">Revision report with SHA-256 for both versions</option>'
                         + '<option value="revision_report_optional_sha256">Revision report with optional SHA-256</option>'
                         + '</select></label>' + area('Original text', 'original', 1024)
                         + '<label>Revised text for comparison or report<textarea name="revised" maxlength="990"></textarea></label>'
                         + '<p>512 characters or 495 combined for comparison. Line endings use LF. Saving does not run tools.</p>'
                         + '<p>Draft ID <code>' + e(draft) + '</code></p></fieldset>', 'Save local text task')
                + action(request, path, hidden('op', 'submit') + hidden('id', identity)
                         + area('Objective instructions', 'instructions', 2400)
                         + '<label>Routes<select name="privacy"><option value="local_only">Local only</option><option value="review_hosted">Consider Gemini for separate review</option></select></label>'
                         + '<label>Missing information to request, if known<input name="question" maxlength="400"></label>'
                         + '<p>Draft objective ID <code>' + e(identity) + '</code></p>', 'Save objective')
                + action(request, path, hidden('op', 'recent'), 'Browse my retained objectives')
                + action(request, path, hidden('op', 'availability'), 'Check worker availability')
                + action(request, path, hidden('op', 'read')
                         + '<label>Saved objective ID<input name="id" maxlength="36" required></label>',
                         'Read objective and history') + '</details>')

    @app.get('/app/workspaces/{workspace_id}/objectives')
    async def objectives_home(request: Request, workspace_id: UUID):
        _, row = await access(request, workspace_id)
        if row['role'] == 'viewer':
            raise HTTPException(403, 'Objective planning unavailable')
        return ui(request, 'Objectives', objective_intake_controls(request, str(workspace_id)), row=row)

    @app.post('/app/workspaces/{workspace_id}/intelligence/objectives')
    async def objective_intake_page(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        if row['role'] == 'viewer':
            raise HTTPException(403, 'Objective planning unavailable')
        values = await read_form(request, max_bytes=98304)
        workspace = str(workspace_id)
        path = workspace_path(workspace, 'intelligence/objectives')
        endpoint = '/v1/intelligence/objectives'
        operation = values.get('op')
        if operation == 'recent':
            before = {}
            if 'before' in values:
                exact(values, 'op', 'before', 'actor')
                if values['actor'] != str(session.user_id):
                    raise HTTPException(403, 'Account changed')
                before = {'before':uid(values['before'])}
            else:
                exact(values, 'op')
            correlation = str(uuid4())
            index = record(await invoke(session, 'POST', endpoint, {'operation':'recent',
                'workspace_id':workspace,'id':correlation,**before}))
            if (index.get('id') != correlation or index.get('actor_id') != str(session.user_id)
                    or index.get('workspace_id') != workspace or index.get('execution_authorized') is not False):
                bad_core()
            content = objective_intake_controls(request, workspace)
            items = rows(index.get('items'), 32)
            if not items:
                content += '<p>No older retained objectives.</p>' if before else '<p>No retained objectives in this workspace.</p>'
            for item in items:
                identifier = uid(item.get('id'))
                caption = ('Cancelled · ' if item.get('cancelled') else '') + str(item.get('created_at'))
                content += action(request, path, hidden('op','read') + hidden('id',identifier),
                                  caption + ' · Open ' + identifier)
            if len(items) == 32:
                content += action(request,path,hidden('op','recent') + hidden('actor',str(session.user_id))
                                  +hidden('before',uid(items[-1]['id'])), 'Browse older objectives')
            return ui(request, 'My retained objectives', content, row=row)
        if operation == 'availability':
            exact(values, 'op')
            content = objective_intake_controls(request, workspace)
            try:
                snapshot = record(await invoke(session, 'POST', '/v1/aai/availability', {'workspace_id': workspace}))
                summary = snapshot.get('summary')
                if (snapshot.get('workspace_id') != workspace or snapshot.get('actor_id') != str(session.user_id)
                        or not isinstance(summary, str) or not 1 <= len(summary) <= 160):
                    bad_core()
                content += '<p role="status">' + e(summary) + '</p>'
            except HTTPException:
                content += '<p role="alert">Worker status unavailable. Try again.</p>'
            return ui(request, 'Objective planning', content, row=row)
        identity = uid(values.get('id'))
        body = {'operation': operation, 'workspace_id': workspace, 'id': identity}
        if operation == 'submit':
            exact(values, 'op', 'id', 'instructions', 'question', 'privacy')
            question = values['question'].strip()
            body['intake'] = {'instructions': values['instructions'], 'surface': 'chat', 'privacy': values['privacy'],
                              'missing_inputs': [{'id': 'details', 'question': question}] if question else []}
        elif operation == 'save_tool_draft':
            exact(values, 'op', 'id', 'task', 'original', 'revised')
            original = values['original'].replace('\r\n', '\n')
            revised = values['revised'].replace('\r\n', '\n')
            if len(original) + len(revised) > (495 if revised else 512):
                invalid()
            body.update(task=values['task'], original=original)
            if revised:
                body['revised'] = revised
        elif operation == 'source_options':
            exact(values, 'op', 'id', 'version', 'actor', 'query', 'collection', 'method', 'confirm')
            method = choice(values['method'], ('text', 'vector', 'hybrid'))
            if values['confirm'] != 'yes' or values['actor'] != str(session.user_id):
                invalid()
            body['discovery'] = dict(query=text(values['query'], 1024), method=method,
                                     collection=values['collection'].strip() or None,
                                     version=integer(values['version'], 1, 16), confirmed=True)
        elif operation == 'revise':
            try:
                contract = decode_execution_json(values['contract'])
            except (KeyError, ValueError, RecursionError):
                invalid()
            targets = []
            if 'target_0' in values:
                sources = contract.get("sources") if isinstance(contract, dict) else None
                if not isinstance(sources, list) or not 1 <= len(sources) <= 12:
                    invalid()
                targets = [f"target_{i}" for i in range(len(sources))]
            exact(values, 'op', 'id', 'version', 'request_id', 'contract', *targets)
            if targets:
                body["source_assignments"] = [values[key] for key in targets]
            body.update(request_id=uid(values['request_id']), version=integer(values['version'], 1, 16), intake=contract)
        elif operation in ('save_answer', 'save_referenced_answer'):
            exact(values, 'op', 'id', 'version', 'digest', 'actor_id', 'confirm')
            if values['confirm'] != 'yes' or uid(values['actor_id']) != str(session.user_id):
                invalid()
            body.update(version=integer(values['version'], 1, 16), actor_id=str(session.user_id),
                        digest=values['digest'], confirmed=True)
        elif operation in ('review_tools', 'queue_tools', 'stop_tools', 'tool_permission', 'publish_tool_result', 'save_remaining', 'save_tool_result'):
            fields = {'review_tools': (), 'queue_tools': ('digest', 'confirm'),
                      'save_tool_result': ('artifact_id', 'digest', 'confirm'),
                      'save_remaining': ('plan_id', 'digest', 'confirm'),
                      'publish_tool_result': ('artifact_id', 'plan_id', 'artifact_version', 'digest', 'confirm'),
                      'stop_tools': ('request_id', 'request_version', 'confirm'),
                      'tool_permission': ('capability', 'enabled', 'digest', 'confirm')}
            exact(values, 'op', 'id', 'version', *fields[operation])
            body['version'] = integer(values['version'], 1, 16)
            if operation != 'review_tools':
                if values['confirm'] != 'yes':
                    invalid()
                body['confirmed'] = True
            if operation == 'queue_tools':
                body['digest'] = values['digest']
            elif operation == 'save_tool_result':
                body.update(artifact_id=uid(values['artifact_id']), digest=values['digest'])
            elif operation == 'save_remaining':
                body.update(plan_id=uid(values['plan_id']), digest=values['digest'])
            elif operation == 'publish_tool_result':
                body.update(artifact_id=uid(values['artifact_id']), plan_id=uid(values['plan_id']),
                            artifact_version=integer(values['artifact_version'], 1, 100), digest=values['digest'])
            elif operation == 'stop_tools':
                body.update(request_id=uid(values['request_id']), request_version=integer(values['request_version'], 1, 16))
            elif operation == 'tool_permission':
                if values['enabled'] not in ('yes', 'no'):
                    invalid()
                body.update(capability=values['capability'], enabled=values['enabled'] == 'yes', digest=values['digest'])
        elif operation == 'choose_release_note':
            exact(values, 'op', 'id', 'request_id', 'version', 'anchor', 'digest', 'replay_id', 'revision', 'choice')
            if values['choice'] not in ('attach', 'remove'):
                invalid()
            body.update(request_id=uid(values['request_id']), version=integer(values['version'], 1, 16),
                        replay_id=uid(values['replay_id']), anchor=values['anchor'], released_digest=values['digest'],
                        choice_version=integer(values['revision'], 0, 7), selected=values['choice'] == 'attach', confirmed=True)
        elif operation == 'clarify_released':
            exact(values, 'op', 'id', 'request_id', 'version', 'anchor', 'digest', 'question_id', 'answer')
            if not values['answer'].strip() or len(values['answer'].encode()) > 400:
                invalid()
            body.update(request_id=uid(values['request_id']), version=integer(values['version'], 1, 16),
                        anchor=values['anchor'], released_digest=values['digest'], answers={values['question_id']: values['answer']})
        elif operation in ('clarify_candidate', 'invalidate_candidate'):
            selecting = operation == 'clarify_candidate'
            exact(values, 'op', 'id', 'request_id', 'version', 'turn', 'anchor', 'digest' if selecting else 'selection')
            body.update(request_id=uid(values['request_id']), version=integer(values['version'], 1, 16),
                        candidate_turn_id=uid(values['turn']), anchor_turn_id=uid(values['anchor']))
            if selecting:
                body.update(selection_reason="Shortlisted for review", candidate_text_digest=values['digest'])
            else:
                body.update(reason="Removed from shortlist", candidate_id=uid(values['selection']))
        elif operation == 'clarify':
            exact(values, 'op', 'id', 'version', 'question_id', 'answer', 'request_id')
            body.update(request_id=uid(values['request_id']), version=integer(values['version'], 1, 16),
                        answers={values['question_id']: values['answer']})
        elif operation in ('launch_preview', 'launch'):
            fields = ('op', 'id', 'proposal_id', 'digest', 'seconds')
            if operation == 'launch' and 'transfer' in values:
                fields += ('transfer',)
                body['transfer_confirmed'] = values['transfer'] == 'yes'
            exact(values, *fields, *(() if operation == 'launch_preview' else ('decision', 'confirm')))
            body.update(proposal_id=uid(values['proposal_id']), digest=values['digest'],
                        seconds=integer(values['seconds'], 30, 300))
            if operation == 'launch':
                if values['confirm'] != 'yes':
                    raise HTTPException(403, 'Confirm exact local execution')
                body.update(decision=values['decision'], confirmed=True)
        elif operation == 'apply_compaction':
            exact(values, 'op', 'id', 'version', 'proposal_id', 'digest', 'request_id', 'confirm')
            if values['confirm'] != 'yes':
                raise HTTPException(403, 'Confirm the evidence revision')
            body.update(proposal_id=uid(values['proposal_id']), request_id=uid(values['request_id']),
                        version=integer(values['version'], 1, 14), digest=values['digest'], confirmed=True)
        elif operation in ('propose', 'accept', 'reject'):
            fields = ('op', 'id', 'version', 'proposal_id')
            exact(values, *fields, *(() if operation == 'propose' else ('digest', 'confirm')))
            body.update(proposal_id=uid(values['proposal_id']), version=integer(values['version'], 1, 16))
            if operation != 'propose':
                if values['confirm'] != 'yes':
                    raise HTTPException(403, 'Confirm exact plan review')
                body.update(digest=values['digest'], confirmed=True)
        elif operation == 'cancel':
            exact(values, 'op', 'id', 'confirm')
            if values['confirm'] != 'yes':
                raise HTTPException(403, 'Confirm cancellation')
        elif operation in ('model_transition', 'cancel_transition'):
            exact(values, 'op', 'id', 'version', 'transition_id',
                  *(('confirmed',) if operation == 'cancel_transition' else ()))
            if operation == 'cancel_transition' and values['confirmed'] != 'yes':
                raise HTTPException(403, 'Confirm model switch cancellation')
            if not re.fullmatch('[0-9a-f]{64}', values['transition_id']):
                invalid()
            body['operation'] = 'read'
        elif operation in ('model_dispatch', 'model_prepare'):
            exact(values, 'op', 'id', 'version', 'route_token', 'confirmed')
            if values['confirmed'] != 'yes' or not re.fullmatch('[0-9a-f]{64}', values['route_token']):
                invalid()
            body['operation'] = 'read'
        elif operation in ('model_status', 'model_cancel'):
            exact(values, 'op', 'id', 'run_id')
            body['operation'] = 'read'
        elif operation == 'deliverables':
            exact(values, 'op', 'id', 'version')
            body['operation'] = 'read'
        elif operation in ('read', 'model_route'):
            exact(values, 'op', 'id')
            body['operation'] = 'read'
        else:
            invalid()

        async def call(data):
            result = record(await invoke(session, 'POST', endpoint, data))
            if (result.get('id'), result.get('workspace_id'), result.get('actor_id')) != (
                identity, workspace, str(session.user_id)
            ):
                bad_core()
            if data['operation'] in ('launch_preview', 'launch'):
                if (type(result.get('execution_authorized')) is not bool
                        or result.get('proposal_id') != data['proposal_id'] or result.get('digest') != data['digest']):
                    bad_core()
            elif result.get('execution_authorized') is not False:
                bad_core()
            return result

        review_conflict = False
        try:
            result = await call(body)
        except HTTPException as exc:
            if exc.status_code != 409 or operation not in ('queue_tools', 'tool_permission', 'stop_tools', 'save_remaining', 'publish_tool_result', 'save_tool_result'):
                raise
            review_conflict = True
            result = await call({'workspace_id': workspace, 'id': identity, 'operation': 'review_tools',
                                 'version': body['version']})
            if result.get('version') != body['version'] or not result.get('tool_review'):
                bad_core()
        if operation == 'source_options':
            version = body['discovery']['version']
            if result.get('version') != version:
                bad_core()
            choices = rows(result.get('reference_choices'), 6)
            current = await call({'workspace_id': workspace, 'id': identity, 'operation': 'read'})
            if current.get('version') != version or current.get('state') not in ('ready_for_planning', 'clarification_required'):
                raise HTTPException(409, 'Read the current objective before selecting a citation')
            intake = record(current.get('intake'))
            content = '<p>Select a chunk to save a new revision for review. Clarifications must be reviewed again.</p>'
            if not choices:
                content += '<p>No new matching citations.</p>'
            for item in choices:
                source = record(decode_execution_json(item['reference']))
                meta = record(source.get('retrieval'))
                if (source.get('kind') != 'document' or meta.get('objective_id') != identity
                        or meta.get('intake_version') != version or not meta.get('receipt_id')):
                    bad_core()
                draft = {**intake, 'sources': [*intake.get('sources', []), source]}
                content += action(request, path, hidden('op', 'revise') + hidden('id', identity)
                                  + hidden('version', str(version)) + hidden('request_id', str(uuid4()))
                                  + hidden('contract', json.dumps(draft, ensure_ascii=False, separators=(',', ':'))),
                                  item['label'])
            content += action(request, path, hidden('op', 'read') + hidden('id', identity), 'Return without changes')
            return ui(request, 'Document evidence', content, row=row)
        launch = None
        if operation in ('save_answer', 'save_referenced_answer'):
            receipt = record(result.get('reference_copy' if operation == 'save_referenced_answer' else 'studio_copy'))
            if (receipt.get('saved') is not True or receipt.get('digest') != body['digest']
                    or result.get('version') != body['version']):
                bad_core()
            plans = {}
        elif operation == 'save_tool_result' and not review_conflict:
            review = record(result.get('tool_review'))
            outputs = list(rows(review.get('results', []), 13))
            if report := record(review.get('remaining', {})).get('report'):
                outputs.append(record(report))
            saved = [item for item in outputs if record(item.get('studio_copy', {})).get('saved') is True]
            if (len(saved) != 1 or saved[0]['id'] != body['artifact_id']
                    or saved[0]['studio_copy']['digest'] != body['digest'] or result.get('version') != body['version']):
                bad_core()
            plans = {}
        elif operation in ('launch_preview', 'launch'):
            launch = result
            result = await call({'workspace_id': workspace, 'id': identity, 'operation': 'read'})
            plans = await call({'workspace_id': workspace, 'id': identity, 'operation': 'plans'})
        elif operation in ('clarify_candidate', 'invalidate_candidate', 'clarify_released', 'choose_release_note'):
            result = await call({'workspace_id': workspace, 'id': identity, 'operation': 'read'})
            plans = await call({'workspace_id': workspace, 'id': identity, 'operation': 'plans'})
        elif operation in ('propose', 'accept', 'reject'):
            plans = result
            result = await call({'workspace_id': workspace, 'id': identity, 'operation': 'read'})
        else:
            plans = await call({'workspace_id': workspace, 'id': identity, 'operation': 'plans'})

        def fields_for(op):
            return hidden('op', op) + hidden('id', identity)

        version = result.get('version')
        if type(version) is not int:
            bad_core()
        with_version = hidden('version', str(version))
        content = objective_intake_controls(request, workspace)
        content += '<h2>Saved objective</h2><p><code>' + e(identity) + '</code> · ' + e(
            result['state'].replace('_', ' ')) + ' · revision ' + str(version) + '</p>'
        if result['state'] in ('ready_for_planning', 'clarification_required'):
            content += action(request, path, fields_for('deliverables') + with_version, 'Review recent results across plans')
            content += action(request, path, fields_for('review_tools') + with_version, 'Review sandbox run')
        if review_conflict:
            content += '<p role="alert">Action unconfirmed. Check the refreshed run, permissions and saved results before taking another action.</p>'
        if result.get('tool_review'):
            review = record(result['tool_review'])
            content += '<h3>Sandbox run</h3><p>' + e(review['summary']) + '</p><p>' + e(review['capacity']) + '</p>'
            if review.get('queue_notice'):
                content += '<p role="status">' + e(review['queue_notice']) + '</p>'
            if review.get('dispatch_notice'):
                content += '<p role="status">' + e(review['dispatch_notice']) + '</p>'
            if review.get('activity'):
                activity = record(review['activity'])
                content += '<p>' + e(activity['summary']) + '</p>'
                if activity.get('impact'):
                    content += '<h4>Dependency impact</h4>' + listing([e(line) for line in activity['impact']])
                content += '<details><summary>Assignments and resource use</summary>'
                content += '<p>Plan ' + e(activity['plan']) + '</p><p>' + e(activity['timing']) + '</p><p>' + e(activity['usage']) + '</p>'
                if activity.get('performance'):
                    content += '<h4>Time and agent usage</h4>' + listing([e(line) for line in activity['performance']])
                content += listing([e(step) for step in activity['steps']]) + '<h4>Queue history</h4>'
                content += listing([e(event) for event in activity['events']]) + '</details>'
            if review.get('original'):
                original = record(review['original'])
                content += '<p>Original objective <code>' + e(original['id']) + '</code></p>'
                content += '<pre>' + e(original['overview']) + '</pre>'
                content += action(request, path, hidden('op', 'read') + hidden('id', original['id']), 'Open original objective')
            def private_copy(item):
                markup = ""
                if item.get('studio_notice'):
                    markup += '<p>' + e(item['studio_notice']) + '</p>'
                if item.get('studio_copy'):
                    copy = record(item['studio_copy'])
                    markup += '<p>' + e(copy['title']) + ' · ' + e(str(copy['bytes'])) + ' bytes</p>'
                    if copy.get('saved') is True:
                        markup += '<p role="status">Saved privately in Studio under Objectives.</p>'
                    else:
                        fields = (fields_for('save_tool_result') + with_version + hidden('artifact_id', item['id'])
                                  + hidden('digest', copy['digest'])
                                  + confirm('Keep this private copy in Studio after the result expires'))
                        markup += action(request, path, fields, 'Save private copy to Studio')
                return markup

            if review.get('remaining'):
                offer = record(review['remaining'])
                if offer.get('draft'):
                    content += '<p>Recovery draft <code>' + e(offer['draft']) + '</code></p>'
                    if offer.get('overview'):
                        content += '<pre>' + e(offer['overview']) + '</pre>'
                        if offer.get('report'):
                            content += private_copy(record(offer['report']))
                    content += action(request, path, hidden('op', 'read') + hidden('id', offer['draft']), 'Open recovery draft')
                else:
                    content += '<h4>Unsent work</h4>'
                    if offer.get('notice'):
                        content += '<p>' + e(offer['notice']) + '</p>'
                    content += ''.join('<pre>' + e(step) + '</pre>' for step in offer['steps'])
                    fields = (fields_for('save_remaining') + with_version + hidden('plan_id', offer['plan'])
                              + hidden('digest', offer['digest']) + confirm('Save these steps separately without running them'))
                    content += action(request, path, fields, 'Save recovery draft')
            for item in rows(review.get('results', []), 13):
                content += '<article><h4>' + e(item['title']) + ' · ' + e(item['status']) + '</h4><pre>' + e(item['answer']) + '</pre>'
                content += private_copy(item)
                if item.get('receipt'):
                    content += '<p>Publication receipt <code>' + e(item['receipt']) + '</code></p>'
                elif item.get('publishable') is True:
                    fields = (fields_for('publish_tool_result') + with_version + hidden('artifact_id', item['id'])
                              + hidden('plan_id', item['plan']) + hidden('artifact_version', str(item['version']))
                              + hidden('digest', item['digest']) + confirm('Publish this result in the workspace'))
                    content += action(request, path, fields, 'Publish this result')
                content += '</article>'
            if review.get('timeline'):
                content += '<ol aria-label="Sandbox step history">' + ''.join(
                    '<li>' + e(event) + '</li>' for event in review['timeline']) + '</ol>'
            if review.get('receipt'):
                content += '<p role="status">' + e(review['receipt']) + '</p>'
            if review.get('blocker'):
                content += '<p>' + e(review['blocker']) + '</p>'
            if review.get('permission_review'):
                content += '<h4>Permissions by step</h4>' + listing([e(line) for line in review['permission_review']])
                content += '<h4>Saved inputs by step</h4>'
            else:
                content += '<p>Saved inputs by step. Unavailable optional work and its dependents may be skipped.</p>'
            for step in review['steps']:
                content += '<pre>' + e(step) + '</pre>'
            for permission in rows(review['permissions'], 3):
                content += '<p>' + e(permission['label']) + '</p>'
                if permission.get('impact'):
                    content += '<p>' + e(permission['impact']) + '</p>'
                if review['owner'] and permission.get('digest'):
                    label = 'Revoke for future workspace runs' if permission['active'] else 'Allow for one hour across this workspace'
                    content += action(request, path, fields_for('tool_permission') + with_version
                                      + hidden('enabled', 'no' if permission['active'] else 'yes')
                                      + hidden('digest', permission['digest']) + hidden('capability', permission['name']) + confirm(label), 'Change permission')
            if review.get('digest'):
                content += action(request, path, fields_for('queue_tools') + with_version + hidden('digest', review['digest'])
                                  + confirm('Authorize these saved operations once on revision ' + str(version)), 'Queue tool run')
            if review.get('request_id'):
                content += action(request, path, fields_for('stop_tools') + with_version
                                  + hidden('request_id', review['request_id']) + hidden('request_version', str(review['request_version']))
                                  + confirm('Stop this tool run. Saved results remain available.'), 'Cancel tool run')
        if operation == 'deliverables':
            if integer(values['version'], 1, 16) != version:
                raise HTTPException(409, 'Review the current revision')
            try:
                page = await invoke(session, 'POST', '/v1/aai/deliverables', {
                    'workspace_id': workspace, 'objective_id': identity, 'version': version})
                content += deliverable_review(page, workspace, str(session.user_id), identity, version)
            except HTTPException:
                content += '<p role="alert">Results unavailable. Refresh the objective before retrying.</p>'
        content += action(request, path, fields_for('model_route'), 'Check local model fit')
        if operation == 'model_route':
            preview = record(await invoke(session, 'POST', '/v1/autonomous/model-route',
                                          {'workspace_id': workspace, 'objective_id': identity}))
            counts = [preview.get(name) for name in ('input_tokens', 'output_reserved', 'context_limit')]
            if (preview.get('capacity_reserved') is not False
                    or preview.get('engine') not in ('llama.cpp', 'transformers')
                    or preview.get('device') not in ('cpu', 'cuda')
                    or any(type(value) is not int or value <= 0 for value in counts)
                    or counts[0] + counts[1] > counts[2]):
                bad_core()
            content += ('<p role="status">Local fit · ' + e(preview['engine']) + ' · '
                        + e(preview['device'].upper()) + ' · ' + str(counts[0]) + ' input + '
                        + str(counts[1]) + ' output tokens within a ' + str(counts[2])
                        + ' token context. No capacity reserved.</p>')
            if preview.get('active_model'):
                content += '<p>Loaded model · ' + e(preview['active_model']) + ' · ' + e(preview.get('active_revision')) + '</p>'
            if preview.get('dispatch_allowed') is True and preview.get('objective_version') == version:
                token = preview.get('route_token')
                if not isinstance(token, str) or not re.fullmatch('[0-9a-f]{64}', token):
                    bad_core()
                content += action(request, path, fields_for('model_dispatch') + with_version
                    + hidden('route_token', token)
                    + '<label><input type="checkbox" name="confirmed" value="yes" required>'
                    + ' Run this saved revision locally and retain the answer.</label>', 'Run local model')
            if preview.get('objective_version') == version:
                if preview.get('plan_required') is True:
                    content += '<p>Only the instructions were measured. Propose a plan to review all dependencies and budgets.</p>'
                transition = preview.get('transition_token')
                if transition and isinstance(transition, str) and re.fullmatch('[0-9a-f]{64}', transition):
                    content += action(request, path, fields_for('model_prepare') + with_version
                        + hidden('route_token', transition)
                        + '<label><input type="checkbox" name="confirmed" value="yes" required>'
                        + 'Switch the shared listener to ' + e(preview.get('suggested_model'))
                        + '. Queued jobs pinned to the previous model may be interrupted.</label>',
                        'Load recommended model')
        if operation == 'model_prepare':
            if integer(values['version'], 1, 16) != version:
                raise HTTPException(409, 'Review the current revision')
            reply = record(await invoke(session, 'POST', '/v1/autonomous/model-prepare', {
                'workspace_id': workspace, 'objective_id': identity, 'confirmed': True,
                'objective_version': version, 'route_token': values['route_token']}))
            if reply.get('state') != 'requested':
                bad_core()
        if operation in ('model_prepare', 'model_transition', 'cancel_transition'):
            if integer(values['version'], 1, 16) != version:
                raise HTTPException(409, 'Review the current revision')
            ticket = reply.get('transition_id') if operation == 'model_prepare' else values['transition_id']
            if not isinstance(ticket, str) or not re.fullmatch('[0-9a-f]{64}', ticket):
                bad_core()
            if operation != 'model_prepare':
                reply = record(await invoke(session, 'POST', '/v1/autonomous/model-transition', {
                    'workspace_id': workspace, 'objective_id': identity, 'transition_id': ticket,
                    'cancel': operation == 'cancel_transition'}))
            phase = reply.get('state')
            if phase not in ('requested', 'draining', 'loading', 'ready', 'restored', 'superseded', 'failed', 'cancellation_requested'):
                bad_core()
            content += '<p role="status">Model switch · ' + e(phase) + '. Check model fit again before execution.</p>'
            if phase in ('requested', 'draining', 'loading'):
                content += action(request, path, fields_for('model_transition') + with_version
                                  + hidden('transition_id', ticket), 'Refresh switch status')
                content += action(request, path, fields_for('cancel_transition') + with_version
                                  + hidden('transition_id', ticket)
                                  + '<label><input type="checkbox" name="confirmed" value="yes" required>'
                                  + 'Request restoration of the previous model.</label>', 'Cancel pending switch')
        if operation in ('model_dispatch', 'model_status', 'model_cancel'):
            if operation == 'model_dispatch':
                if integer(values['version'], 1, 16) != version:
                    raise HTTPException(409, 'Review the current revision')
                receipt = record(await invoke(session, 'POST', '/v1/autonomous/model-dispatch', {
                    'workspace_id': workspace, 'objective_id': identity, 'confirmed': True,
                    'objective_version': version, 'route_token': values['route_token']}))
                run_id = uid(receipt.get('id'), upstream=True)
            else:
                run_id = uid(values.get('run_id'))
            lookup = {'workspace_id': workspace, 'id': run_id}
            if operation == 'model_cancel':
                await invoke(session, 'POST', '/v1/local/runs', {**lookup, 'operation': 'cancel'})
            job = record(await invoke(session, 'POST', '/v1/local/runs', {**lookup, 'operation': 'read'}))
            if (job.get('workspace_id'), job.get('actor_id'), job.get('id')) != (
                    workspace, str(session.user_id), run_id):
                bad_core()
            content += '<p role="status">Local run ' + e(run_id) + ' · ' + e(job['state']) + '</p>'
            if job['state'] in ('running', 'queued'):
                content += action(request, path, fields_for('model_status') + hidden('run_id', run_id),
                                  'Refresh local run')
                if not job.get('cancel_requested'):
                    content += action(request, path, fields_for('model_cancel') + hidden('run_id', run_id),
                                      'Cancel local run')
            elif job['state'] == 'succeeded':
                answer = record(job.get('result')).get('text')
                if not isinstance(answer, str):
                    bad_core()
                content += '<pre>' + e(answer) + '</pre>'
            try:
                content += model_handoff(await invoke(session, 'POST', '/v1/autonomous/model-history', lookup), run_id)
            except HTTPException:
                content += '<p>Model handoff history unavailable.</p>'
            if job['state'] not in ('running', 'queued'):
                try:
                    receipts = rows(await invoke(session, 'POST', '/v1/autonomous/model-releases',
                                                 lookup, array=True), 32)
                    details = ''
                    for receipt in receipts:
                        if (receipt.get('job_id') != run_id or receipt.get('objective_id') != identity
                                or type(receipt.get('objective_version')) is not int or receipt['objective_version'] != version
                                or type(receipt.get('attempt')) is not int or not 1 <= receipt['attempt'] <= 5
                                or receipt.get('reservation_released') is not True
                                or receipt.get('device') not in ('cpu', 'cuda')):
                            bad_core()
                        details += ('<li>Attempt ' + str(receipt['attempt']) + ' · '
                                    + e(receipt['device'].upper()) + ' reservation released '
                                    + e(receipt.get('released_at')) + ' · '
                                    + e(receipt.get('release_reason')) + '</li>')
                    content += ('<ul>' + details + '</ul><p>Physical memory reclamation is unverified.</p>'
                                if details else '<p>No release recorded yet.</p>')
                except HTTPException:
                    content += '<p>Release evidence unavailable.</p>'
        execution = result.get('execution') or {}
        if execution:
            content += '<p>Objective job ' + e(execution['id']) + ' · ' + e(execution['state'].replace('_', ' ')) + (
                ' · cancellation requested' if execution.get('cancellation_requested') else '') + '</p>'
        if execution.get('state') == 'succeeded':
            if result.get('synthesis_notice'):
                content += '<p role="status">' + e(result['synthesis_notice']) + '</p>'
                if result.get('synthesis_output'):
                    content += '<pre>' + e(result['synthesis_output']) + '</pre>'
                    content += citation_section(result)
            if result.get('sandbox_output'):
                content += '<h3>Sandbox result</h3><pre>' + e(result['sandbox_output']) + '</pre>'
            elif result.get('sandbox_notice'):
                content += '<p role="status">' + e(result['sandbox_notice']) + '</p>'
            if result.get('studio_notice'):
                content += '<p role="status">' + e(result['studio_notice']) + '</p>'
            if result.get('reference_copy_notice'):
                content += '<p>' + e(result['reference_copy_notice']) + '</p>'
            for key, op, label in (('studio_copy', 'save_answer', 'Save private copy to Studio'),
                                   ('reference_copy', 'save_referenced_answer', 'Save private copy with source references')):
                if not result.get(key):
                    continue
                copy = record(result[key])
                content += '<p>' + e(copy['title']) + ' · ' + e(copy['bytes']) + ' bytes</p>'
                if copy['saved']:
                    content += '<p role="status">Saved privately in Studio under Objectives.</p>'
                else:
                    content += '<p>The private copy stays in Studio after this result expires.</p>'
                    content += action(request, path, fields_for(op) + with_version
                                      + hidden('digest', copy['digest']) + hidden('actor_id', str(session.user_id))
                                      + hidden('confirm', 'yes'), label)
        if execution.get('graph_revision'):
            content += '<p>Graph revision ' + e(execution['graph_revision']) + ' · active jobs ' + e(execution['graph_active']) + (
                ' · open' if execution['graph_open'] else ' · closed') + '</p>'
        if result.get("answer_history_notice"):
            content += "<p>" + e(result["answer_history_notice"]) + "</p>"
        if result.get("answer_history"):
            content += "<details><summary>Saved clarification answers</summary>"
            for item in rows(result["answer_history"], 120):
                status = "In use" if item["active"] is True else "Earlier answer"
                content += ("<p>Revision " + e(item["version"]) + " · " + status + "</p><p>"
                            + e(item["question"]) + "</p><pre>" + e(item["answer"]) + "</pre>")
            content += "</details>"
        for prior in rows(result.get('intake_history', []), 6):
            content += '<p>Earlier revision ' + e(prior['previous_version']) + ' · ' + e(
                (prior.get('intake') or {}).get('instructions', 'Unavailable')) + '</p>'
        if result.get("release_notice"):
            content += "<p>" + e(result["release_notice"]) + "</p>"
        if result.get("release_notes"):
            content += "<p>Save a note for review. You can attach it to an eligible local task before approving the exact prompt. Neither action starts work.</p>"
            for note in rows(result["release_notes"], 11):
                if note["answer"]:
                    content += "<p>" + e(note["outcome"]) + " · " + e(note["answer"]) + "</p>"
                    if note.get("selected"):
                        content += "<p>Attached to the local prompt for " + e(note["anchor"]) + ".</p>"
                    if note.get("editable"):
                        remove = note["selected"]
                        content += action(request, path, fields_for("choose_release_note") + with_version
                                          + hidden("request_id", str(uuid4())) + hidden("anchor", note["anchor"])
                                          + hidden("digest", note["digest"]) + hidden("replay_id", note["replay_id"])
                                          + hidden("revision", str(note["choice_version"]))
                                          + hidden("choice", "remove" if remove else "attach"),
                                          "Remove from local prompt" if remove else "Attach to local prompt")
                else:
                    content += action(request, path, fields_for("clarify_released") + with_version
                                      + hidden("request_id", str(uuid4())) + hidden("anchor", note["anchor"])
                                      + hidden("digest", note["digest"]) + hidden("question_id", note["key"])
                                      + area(note["outcome"] + " · 400 UTF-8 bytes maximum", "answer", 400), "Save review note")
        if result.get('intake'):
            intake = record(result['intake'])
            if result['state'] in ('ready_for_planning', 'clarification_required'):
                if result.get("evidence_review"):
                    content += action(request, path, fields_for("revise") + with_version + hidden("request_id", str(uuid4()))
                                      + hidden("contract", json.dumps(intake, ensure_ascii=False, separators=(",", ":")))
                                      + evidence_fields(result["evidence_review"]), "Save evidence assignments")
                if result.get("summary_revision"):
                    revision = record(result["summary_revision"])
                    content += "<h3>Reduce oversized model inputs</h3><p>" + e(revision["description"]) + "</p>"
                    content += action(request, path, fields_for("revise") + with_version
                                      + hidden("request_id", str(uuid4())) + hidden("contract", revision["contract"]),
                                      "Save revised draft for review")
                if result.get("shortlist_notice"):
                    content += "<p>" + e(result["shortlist_notice"]) + "</p>"
                if result.get("shortlist_options"):
                    content += "<details><summary>Review earlier answers</summary><p>Shortlists apply to this version. Attaching creates a revision and requires fresh clarification answers.</p>"
                    for item in rows(result["shortlist_options"], 48):
                        op = 'invalidate_candidate' if item.get("selection") else 'clarify_candidate'
                        key = "selection" if item.get("selection") else "digest"
                        content += action(request, path, fields_for(op) + with_version + hidden("request_id", str(uuid4()))
                                          + hidden("turn", item["turn"]) + hidden("anchor", item["anchor"])
                                          + hidden(key, item[key]), item["label"])
                    content += "</details>"
                if result.get("shortlist_revision"):
                    content += action(request, path, fields_for("revise") + with_version + hidden("request_id", str(uuid4()))
                                      + hidden("contract", result["shortlist_revision"]), "Attach shortlisted answers as a new revision")
                if result.get("reference_notice"):
                    content += "<p>" + e(result["reference_notice"]) + "</p>"
                content += action(request, path, fields_for('source_options') + with_version
                                  + hidden('actor', str(session.user_id)) + input_box('Find document evidence', 'query', limit=256)
                                  + '<label>Collection (optional)<input name="collection" maxlength="80"></label>'
                                  + select('Search method', 'method', ('text', 'vector', 'hybrid'))
                                  + confirm('Search my accessible documents. Vector and hybrid search embed the query locally.'),
                                  'Find exact citations')
                for option in rows(result.get("reference_choices", []), 52):
                    revised = {**intake, "sources": [*intake.get("sources", []), decode_execution_json(option["reference"])]}
                    content += action(request, path, fields_for("revise") + with_version + hidden("request_id", str(uuid4()))
                                      + hidden("contract", json.dumps(revised, ensure_ascii=False, separators=(",", ":"))),
                                      option["label"])
                content += action(request, path, fields_for('revise') + with_version + hidden('request_id', str(uuid4()))
                                  + area('Edit objective contract and sources', 'contract', 24576,
                                         json.dumps(intake, ensure_ascii=False, separators=(',', ':'))), 'Save new revision for review')
            content += '<p>' + e(intake['instructions']) + '</p>'
            given = result.get('answers') or {}
            for missing in rows(intake.get('missing_inputs', []), 8):
                if missing['id'] in given:
                    content += '<p>' + e(missing['question']) + ' · ' + e(given[missing['id']]) + '</p>'
                elif missing['id'] in ('source_evidence', 'objective_conflict'):
                    content += '<p>' + e(missing['question']) + '</p>'
                elif result['state'] == 'clarification_required':
                    def answer_form(value=""):
                        return action(request, path, fields_for('clarify') + with_version
                                      + hidden('question_id', missing['id']) + hidden('request_id', str(uuid4()))
                                      + area(missing['question'], 'answer', 400, value), 'Save clarification')
                    content += answer_form()
                    prior = result.get("previous_answers", {}).get(missing["id"])
                    if prior:
                        content += (f'<details><summary>Review answer from version {int(prior["version"])}</summary>'
                                    + answer_form(prior["answer"]) + '</details>')
        for item in rows((result.get('assessment') or {}).get('deliverables', []), 2400):
            content += '<p>' + e(item['clause']) + ' · ' + e(item['intent'].replace('_', ' ')) + '</p>'
        if result['state'] == 'ready_for_planning':
            if result.get("can_interpret") and result.get("can_continue_interpretation"):
                revised = {**result["intake"], "interpretation_only": True, "continue_after_interpretation": True}
                content += action(request, path, fields_for("revise") + with_version + hidden("request_id", str(uuid4()))
                                  + hidden("contract", json.dumps(revised)), "Prepare interpretation and reviewed follow-up")
            content += action(request, path, fields_for('propose') + with_version
                              + hidden('proposal_id', str(uuid4())), 'Propose plan')
        if result['state'] in ('ready_for_planning', 'clarification_required') or (
                result['state'] == 'admitted' and (execution.get('graph_open') or execution.get('state') in ('queued', 'running'))):
            content += action(request, path, fields_for('cancel')
                              + '<label><input type="checkbox" name="confirm" value="yes" required>Confirm cancellation</label>',
                              'Cancel objective')
        for evaluation in rows(plans.get('evaluations', []), 16):
            if evaluation['state'] != 'completed':
                content += '<p>Planning evaluation · ' + e(evaluation['state'].replace('_', ' ')) + '</p>'
                if (evaluation.get('retryable') is True and evaluation.get('intake_version') == version
                        and result['state'] == 'ready_for_planning'):
                    content += action(request, path, fields_for('propose') + hidden('version', str(evaluation['intake_version']))
                                      + hidden('proposal_id', evaluation['proposal_id']), 'Resume planning evaluation')
        for proposal in rows(plans.get('proposals', []), 8):
            content += '<details><summary>Plan ' + e(proposal['revision']) + ' · ' + e(
                proposal['state'].replace('_', ' ')) + '</summary>'
            if proposal.get('plan'):
                plan = record(proposal['plan'])
                content += '<p>Strategy ' + e(plan['strategy'].replace('_', ' ')) + '</p>'
                if (proposal['state'] == 'accepted' and proposal.get('intake_version') == version
                        and proposal.get('evidence_summary')):
                    content += '<p><strong>' + e(proposal['evidence_summary']) + '</strong></p>'
                for note in proposal.get('review_notes', []):
                    content += '<p>' + e(note) + '</p>'
                if plan.get('route_graph'):
                    content += '<pre>' + e(json.dumps(plan['route_graph'], ensure_ascii=False, indent=2)) + '</pre>'
                for task in rows(plan['tasks'], 15):
                    content += '<p>' + e(task['id']) + ' · ' + e(', '.join(task['deliverables'])) + (
                        ' · after ' + e(', '.join(task['after'])) if task['after'] else '') + '</p>'
                for route in rows(plan.get('routes', []), 64):
                    content += '<p>' + e(route['model']) + ' · ' + e(route['reason']) + ' · measured input ' + e(
                        route['input_tokens'] if route['input_tokens'] is not None else 'unavailable') + '</p>'
                for blocker in plan.get('blockers', []):
                    content += '<p>' + e(blocker.replace('_', ' ')) + '</p>'
            current_plan = (proposal.get('intake_version') == version and result['state'] == 'ready_for_planning')
            eligible = (proposal.get('plan') or {}).get('blockers') == []
            if proposal['state'] == 'accepted' and eligible and proposal.get('intake_version') == version:
                seconds = 300 if proposal['plan'].get('deterministic') else 60 if proposal['plan']['strategy'] == 'direct' else 180
                review_fields = (hidden('proposal_id', proposal['id']) + hidden('digest', proposal['digest'])
                                 + hidden('seconds', str(seconds)))
                if current_plan:
                    content += action(request, path, fields_for('launch_preview') + review_fields,
                                      'Review exact execution')
                if (launch and launch['proposal_id'] == proposal['id'] and launch['digest'] == proposal['digest']
                        and (launch.get('job') or current_plan)):
                    if launch.get('job'):
                        job = record(launch['job'])
                        content += '<p>Objective job ' + e(job['id']) + ' · ' + e(job['state']) + '</p>'
                    else:
                        content += '<pre>' + e(launch.get('prompt', '')) + '</pre>'
                        for route in rows(launch.get('routes', []), 64):
                            content += '<p>' + e(route['model']) + ' · ' + e(route['processor']) + ' · ' + e(
                                route['input_tokens']) + (' input token upper bound</p>' if route.get('transfer') else ' measured input tokens</p>')
                            consent = ''
                            if route.get('transfer'):
                                content += '<pre>' + e(route['transfer']) + '</pre>'
                                consent = '<label><input type="checkbox" name="transfer" value="yes" required>Consent to this Gemini transfer</label>'
                            content += action(request, path, fields_for('launch') + review_fields
                                + hidden('decision', route['decision']) + consent
                                + '<label><input type="checkbox" name="confirm" value="yes" required>Confirm exact execution</label>',
                                'Authorize execution')
            if proposal['state'] == 'awaiting_review' and current_plan:
                if proposal.get('compaction_action'):
                    content += action(request, path, fields_for('apply_compaction') + with_version
                                      + hidden('request_id', str(uuid4())) + hidden('proposal_id', proposal['id'])
                                      + hidden('digest', proposal['digest'])
                                      + '<label><input type="checkbox" name="confirm" value="yes" required>'
                                        'Save as a new revision and review clarification answers again</label>',
                                      proposal['compaction_action'])
                for op in (('accept', 'reject') if eligible else ('reject',)):
                    content += action(request, path, fields_for(op) + with_version + hidden('proposal_id', proposal['id'])
                                      + hidden('digest', proposal['digest'])
                                      + '<label><input type="checkbox" name="confirm" value="yes" required>Confirm exact plan review</label>',
                                      op.capitalize() + ' plan')
            content += '</details>'
        return ui(request, 'Objective planning', content, row=row)

    def route_controls(request,workspace):
        path=workspace_path(workspace,'intelligence')
        fields=(hidden('id',str(uuid4()))+area('Objective','objective',2400)
            +'<label>Routing preference<select name="preference"><option value="local">Local only</option>'
             '<option value="auto">Consider both, prefer local</option><option value="gemini">Prefer Gemini</option></select></label>'
             '<label><input type="checkbox" name="graph_outline" value="yes">Draft a private model-generated graph (512-token planner output)</label>'
             '<label>Optional routed run or workflow occurrence ID<input name="source_id" maxlength="36"></label>'
             '<label><input type="checkbox" name="join_released" value="yes">Include up to three released sibling branches for local synthesis. Choose Local only and a routed source.</label>'
             '<label>Hosted ceiling for root or next allocation<input name="total" type="number" min="2" max="4001280"></label>'
            +input_box('Output tokens','maximum',256,kind='number',min_value=1,max_value=512)
            +input_box('Delay after approval in seconds','delay',0,kind='number',min_value=0,max_value=180)
            +input_box('Deadline including delay in seconds','seconds',300,kind='number',min_value=30,max_value=300))
        return ('<details><summary>Choose an execution route</summary>'+action(request,path,fields,'Preview routes')
            +action(request,path,hidden('history','yes'),'Read decisions and capabilities')+'</details>'
            +objective_intake_controls(request,workspace))

    @app.post('/app/workspaces/{workspace_id}/intelligence')
    async def routing_page(request:Request,workspace_id:UUID):
        session,row=await access(request,workspace_id)
        local=enabled('THINKFRAME_LOCAL_INFERENCE_ENABLED') and enabled('THINKFRAME_LOCAL_DURABLE_ENABLED')
        hosted=gemini_chat_enabled()
        if not (local or hosted) or row['role']=='viewer':
            raise HTTPException(403,'Routes unavailable')
        endpoint='/v1/'+('intelligence' if local and hosted else 'gemini' if hosted else 'local')+'/routes'
        values=await read_form(request,max_bytes=32768)
        workspace=str(workspace_id)
        path=workspace_path(workspace,'intelligence')
        reviewed_kind=None
        reviewed_provider=None
        accepted_plan=None
        if 'stop_root' in values:
            exact(values,'stop_root','confirm')
            if values['confirm']!='yes':
                invalid()
            body={'id':uid(values['stop_root']),'operation':'stop','consent':True}
        elif 'graph_read' in values:
            exact(values,'graph_read')
            body={'id':uid(values['graph_read']),'operation':'graph'}
        elif 'adaptation_read' in values:
            exact(values,'adaptation_read')
            body={'id':uid(values['adaptation_read']),'operation':'graph_adaptation'}
        elif 'propose_revision' in values:
            exact(values,'propose_revision','id','actor_id','graph_digest','target_node','interpretation_answer')
            if values['propose_revision']!='yes' or uid(values['actor_id'])!=str(session.user_id):
                invalid()
            if (not re.fullmatch(r'[a-f0-9]{64}',values['graph_digest']) or values['target_node']
                    and not re.fullmatch(r'[a-z][a-z0-9_-]{0,15}',values['target_node'])):
                invalid()
            root=uid(values['id'])
            body={'operation':'propose_revision','id':root,'graph_root':root,'graph_digest':values['graph_digest']}
            if values['interpretation_answer'].strip():
                body['interpretation_clarification']=values['interpretation_answer'].strip()
            if values['target_node']:
                body['graph_node']=values['target_node']
        elif 'reject_revision' in values:
            exact(values,'reject_revision','id','actor_id','graph_digest','proposal_id','proposal_digest','confirm')
            if (values['reject_revision']!='yes' or values['confirm']!='yes' or uid(values['actor_id'])!=str(session.user_id)
                    or any(not re.fullmatch(r'[a-f0-9]{64}',values[key]) for key in ('graph_digest','proposal_digest'))):
                invalid()
            root=uid(values['id'])
            body={'operation':'reject_revision','id':root,'graph_root':root,'graph_digest':values['graph_digest'],
                  'proposal_id':uid(values['proposal_id']),'proposal_digest':values['proposal_digest'],'consent':True}
        elif 'accept_revision' in values:
            exact(values,'accept_revision','id','actor_id','graph_digest','proposal_id','proposal_digest','previous_revision','new_graph_digest','confirm')
            if (values['accept_revision']!='yes' or values['confirm']!='yes' or uid(values['actor_id'])!=str(session.user_id)
                    or not values['previous_revision'].isdigit() or not 1<=int(values['previous_revision'])<=7
                    or any(not re.fullmatch(r'[a-f0-9]{64}',values[key]) for key in ('graph_digest','proposal_digest','new_graph_digest'))):
                invalid()
            root=uid(values['id'])
            body={'operation':'accept_revision','id':root,'graph_root':root,'graph_digest':values['graph_digest'],
                  'proposal_id':uid(values['proposal_id']),'proposal_digest':values['proposal_digest'],'consent':True}
            accepted_plan={'previous_revision':int(values['previous_revision']),'graph_digest':values['new_graph_digest']}
        elif 'graph_bind' in values:
            exact(values,'graph_bind','graph_digest','confirm')
            if values['confirm']!='yes':
                invalid()
            body={'id':uid(values['graph_bind']),'operation':'bind_graph','graph_digest':values['graph_digest'],'consent':True}
        elif 'graph_authorize' in values or 'graph_revoke' in values:
            control='graph_authorize' if 'graph_authorize' in values else 'graph_revoke'
            exact(values,'id','actor_id','graph_root','graph_node','graph_digest',control,'confirm')
            if values['confirm']!='yes' or values[control]!='yes':
                invalid()
            if uid(values['actor_id'])!=str(session.user_id):
                raise HTTPException(403,'Graph approval belongs to a different signed-in user')
            identifier,root=uid(values['id']),uid(values['graph_root'])
            if (identifier!=root or not re.fullmatch(r'[a-z][a-z0-9_-]{0,15}',values['graph_node'])
                    or not re.fullmatch(r'[a-f0-9]{64}',values['graph_digest'])):
                invalid()
            body={'id':identifier,'graph_root':root,'graph_digest':values['graph_digest'],'consent':True}
            if control=='graph_authorize':
                body.update(operation='authorize_nodes',graph_nodes=[values['graph_node']])
            else:
                body.update(operation='revoke_node_authorization',graph_node=values['graph_node'])
        elif 'cancel_node' in values or 'cancel_branch' in values:
            if 'cancel_node' in values:
                exact(values,'id','graph_root','graph_node','graph_digest','cancel_node','confirm')
                operation='cancel_node'
            else:
                exact(values,'id','graph_root','graph_node','graph_digest','cancel_branch','confirm')
                operation='cancel_branch'
            if values['confirm']!='yes':
                invalid()
            body={'id':uid(values['id']),'operation':operation,'graph_root':uid(values['graph_root']),
                  'graph_node':values['graph_node'],'graph_digest':values['graph_digest'],'consent':True}
        elif 'graph_node' in values:
            if 'media_route' in values:
                exact(values,'id','graph_root','graph_node','graph_digest','media_route',
                      'media_source_token','media_caption_source_token', *(['media_completion_seconds'] if 'media_completion_seconds' in values else []))
                try:
                    media_route=decode_execution_json(values['media_route'])
                except (ValueError,RecursionError):
                    invalid()
                if not isinstance(media_route,dict):
                    invalid()
                body={'id':uid(values['id']),'operation':'preview','graph_root':uid(values['graph_root']),
                      'graph_node':values['graph_node'],'graph_digest':values['graph_digest'],
                      'media_route':media_route,
                      'media_source_token':values['media_source_token'] or None,
                      'media_caption_source_token':values['media_caption_source_token'] or None}
                if 'media_completion_seconds' in values:
                    body['media_completion_seconds']=integer(values['media_completion_seconds'],60,3060)
            else:
                if 'id' in values:
                    exact(values,'id','graph_root','graph_node','graph_digest')
                    identifier=uid(values['id'])
                else:
                    exact(values,'graph_root','graph_node','graph_digest')
                    identifier=str(uuid4())
                body={'id':identifier,'operation':'preview','graph_root':uid(values['graph_root']),
                      'graph_node':values['graph_node'],'graph_digest':values['graph_digest']}
        elif 'history' in values:
            exact(values,'history')
            body={'id':str(uuid4()),'operation':'history'}
        elif 'decision' in values:
            reviewed_provider=choice(values.get('provider'),('local','gemini','local_media','local_tool'))
            reviewed_kind=choice(values.get('review_kind'),('direct','model','media','tool'))
            exact(values,'decision','payload','confirm','actor_id','review_kind','provider',
                  *(('context_transfer',) if reviewed_provider=='gemini' else ()))
            if values['confirm']!='yes':
                invalid()
            if uid(values['actor_id'])!=str(session.user_id):
                raise HTTPException(403,'Operation review belongs to a different signed-in user')
            if reviewed_provider=='gemini' and values['context_transfer']!='yes':
                raise HTTPException(403,'Explicit consent to transfer this exact payload is required')
            try:
                body=decode_execution_json(values['payload'])
            except (ValueError,RecursionError):
                invalid()
            if (not isinstance(body,dict) or body.get('operation')!='preview'
                    or body.get('workspace_id')!=workspace
                    or not re.fullmatch(r'[a-f0-9]{64}',values['decision'])):
                invalid()
            uid(body.get('id'))
            if reviewed_kind in ('model','media','tool'):
                uid(body.get('graph_root'))
                if (not isinstance(body.get('graph_node'),str)
                        or not re.fullmatch(r'[a-z][a-z0-9_-]{0,15}',body['graph_node'])
                        or not isinstance(body.get('graph_digest'),str)
                        or not re.fullmatch(r'[a-f0-9]{64}',body['graph_digest'])):
                    invalid()
            if (reviewed_kind=='direct' and body.get('graph_root')
                    or reviewed_kind in ('direct','model') and reviewed_provider not in ('local','gemini')
                    or reviewed_kind=='media' and reviewed_provider!='local_media'
                    or reviewed_kind=='tool' and reviewed_provider!='local_tool'):
                invalid()
            body.update(operation='submit',decision=values['decision'],consent=True)
            if reviewed_kind=='model' and reviewed_provider=='gemini':
                body['context_transfer_consent']=True
        else:
            join=choice(values.pop('join_released','no'),('yes','no'))
            graph_outline=choice(values.pop('graph_outline','no'),('yes','no'))
            exact(values,'id','objective','source_id','total','seconds','maximum','preference','delay')
            try:
                body={'id':uid(values['id']),'objective':values['objective'],'preference':values['preference'],'join_released':join=='yes','graph_outline':graph_outline=='yes',
                      'source_id':uid(values['source_id']) if values['source_id'] else None,
                      'max_output':int(values['maximum']),'seconds':int(values['seconds']),'delay':int(values['delay']),
                      'aggregate_total_limit':int(values['total']) if values['total'] else None,'operation':'preview'}
            except ValueError:
                invalid()
        body['workspace_id']=workspace
        result=bound(await invoke(session,'POST',endpoint,body),workspace,uid(body['id']))
        if result.get('actor_id')!=str(session.user_id):
            bad_core()
        if body['operation']=='preview' and body.get('graph_root') and any(
                result.get(key)!=body[key] for key in ('graph_root','graph_node','graph_digest')):
            bad_core()
        if body['operation'] in ('authorize_nodes','revoke_node_authorization'):
            selected=body.get('graph_nodes',[body.get('graph_node')])
            if (result.get('operation')!=body['operation'] or result.get('graph_digest')!=body['graph_digest']
                    or not all(any(node.get('id')==node_id for node in rows(result.get('nodes'),15)) for node_id in selected)
                    or body['operation']=='authorize_nodes' and result.get('graph_nodes')!=selected
                    or body['operation']=='revoke_node_authorization' and result.get('graph_node')!=body['graph_node']):
                bad_core()
        content=route_controls(request,workspace)
        if body['operation']=='graph_adaptation':
            result=adaptation_report(result,workspace,str(session.user_id),body['id'])
        if body['operation']=='propose_revision':
            if (result.get('operation')!='propose_revision' or result.get('graph_digest')!=body['graph_digest']
                    or result.get('state') not in ('review_required','no_safe_alternative')):
                bad_core()
            if result['state']=='review_required':
                proposal=adaptive_proposal(result.get('proposal'),workspace,str(session.user_id),body['id'])
                if proposal['previous_graph_digest']!=body['graph_digest'] or proposal['previous_revision']!=result.get('graph_revision'):
                    bad_core()
                content+='<p>Immutable alternative proposal recorded: '+e(proposal['id'])+'. Review its full changes before accepting the plan.</p>'
            elif result.get('proposal') is not None:
                bad_core()
            else:
                content+='<p>No safe alternative was found under current evidence, capabilities and resources.</p>'
            try:
                result=adaptation_report(await invoke(session,'POST',endpoint,{'operation':'graph_adaptation','workspace_id':workspace,'id':body['id']}),workspace,str(session.user_id),body['id'])
            except HTTPException:
                return ui(request,'Adaptive plans',content+'<p>Current history could not be refreshed. Read it before another change.</p>'
                    +action(request,path,hidden('adaptation_read',body['id']),'Read current adaptation state'),row=row)
            body={**body,'operation':'graph_adaptation'}
        if body['operation']=='reject_revision':
            if (result.get('state')!='rejected' or result.get('execution_authorized') is not False
                    or any(result.get(key)!=body[key] for key in ('operation','proposal_id','proposal_digest','graph_digest'))):
                bad_core()
            content+='<p>Neural replacement proposal rejected.</p>'
            result=adaptation_report(await invoke(session,'POST',endpoint,
                {'operation':'graph_adaptation','workspace_id':workspace,'id':body['id']}),workspace,str(session.user_id),body['id'])
            body={**body,'operation':'graph_adaptation'}
        if body['operation']=='accept_revision':
            if (result.get('operation')!='accept_revision' or result.get('state')!='accepted' or result.get('execution_authorized') is not False
                    or result.get('proposal_id')!=body['proposal_id'] or result.get('proposal_digest')!=body['proposal_digest']
                    or result.get('previous_graph_digest')!=body['graph_digest'] or not accepted_plan
                    or result.get('previous_revision')!=accepted_plan['previous_revision']
                    or result.get('graph_revision')!=accepted_plan['previous_revision']+1 or result.get('graph_digest')!=accepted_plan['graph_digest']):
                bad_core()
            graph=bound(result.get('graph'),workspace,body['id'])
            if (graph.get('actor_id')!=str(session.user_id) or graph.get('state')!='bound'
                    or not isinstance(graph.get('graph_digest'),str) or not re.fullmatch(r'[a-f0-9]{64}',graph['graph_digest'])
                    or not 2<=len(rows(graph.get('nodes'),15))<=15):
                bad_core()
            content+='<p>Plan revision '+e(result['graph_revision'])+' confirmed from proposal '+e(body['proposal_id'])+'. Execution permissions remain separate; current graph state is refreshed.</p>'
            body={**body,'operation':'graph'};result=graph
        if body['operation']=='submit' and reviewed_kind in ('model','media'):
            if (result.get('decision')!=body['decision'] or result.get('operation_kind')!=reviewed_kind
                    or result.get('provider')!=reviewed_provider
                    or any(result.get(key)!=body[key] for key in ('graph_root','graph_node','graph_digest'))
                    or result.get('authorization_state') not in ('authorized','revoked','expired')
                    or not isinstance(result.get('grant_digest'),str)
                    or not re.fullmatch(r'[a-f0-9]{64}',result['grant_digest'])
                    or not isinstance(result.get('expires_at'),str)):
                bad_core()
            graph=bound(result.get('graph'),workspace,body['graph_root'])
            graph_nodes=rows(graph.get('nodes'),15)
            if (graph.get('actor_id')!=str(session.user_id) or graph.get('state')!='bound'
                    or not isinstance(graph.get('graph_digest'),str)
                    or not re.fullmatch(r'[a-f0-9]{64}',graph['graph_digest']) or len(graph_nodes)<2
                    or any(not isinstance(node.get('id'),str) for node in graph_nodes)
                    or len({node['id'] for node in graph_nodes})!=len(graph_nodes)
                    or graph['graph_digest']==body['graph_digest']
                    and not any(node['id']==body['graph_node'] for node in graph_nodes)):
                bad_core()
            content+='<h2>Confirmed '+e(reviewed_kind)+' authorization</h2>'
            content+='<p>Authorization: '+e(result['authorization_state'])+' · Provider: '+e(result['provider'])+' · Expires: '+e(result['expires_at'])+'</p>'
            content+='<p>Request: '+e(body['id'])+' · Objective: '+e(body['graph_root'])+' · Node: '+e(body['graph_node'])+'</p>'
            content+='<p>Reviewed graph: '+e(body['graph_digest'])+' · Review: '+e(body['decision'])+' · Grant: '+e(result['grant_digest'])+'</p>'
            content+='<p>The confirmed authorization permits only this reviewed operation. Current admission, job identity and execution state appear in the refreshed graph.</p>'
            if graph['graph_digest']!=body['graph_digest']:
                content+='<p>The graph revision changed after this review. This receipt belongs to the reviewed revision; the current graph shows its own authorization state.</p>'
            # Rendering uses the fresh graph; the original approved request was submitted unchanged.
            body={**body,'id':body['graph_root'],'operation':'graph'}
            result=graph

        def approval_fields(decision,kind,provider):
            return (hidden('payload',json.dumps(body))+hidden('decision',decision)
                +hidden('actor_id',str(session.user_id))+hidden('review_kind',kind)+hidden('provider',provider))

        if body['operation']=='stop':
            content+='<p>Stop requested for '+e(body['id'])+'. Already sent requests still require settlement.</p>'
        elif body['operation']=='submit':
            if result.get('decision')!=body['decision'] or result.get('authorization_state') is not None:
                bad_core()
            destination=('local-runs/'+body['id'] if result.get('kind')=='local_chat'
                          else 'gemini-chat' if result.get('kind')=='gemini_chat'
                          else 'intelligence' if result.get('kind') in ('workflow_run','neural_media')
                          else 'intelligence')
            content+='<p>'+e(result['state'])+' · '+e(body['id'])+(' · Eligible from '+e(result['available_at']) if result.get('available_at') else '')+'</p>'+link(workspace_path(workspace,destination),'Activity and cancellation')
        elif body['operation'] in ('cancel_node','cancel_branch'):
            content+='<p>'+e(result.get('state','cancel_requested'))+' · '+e(body['operation'])+' for '+e(body['graph_node'])+'</p>'
            for item in rows(result.get('cancellations',[]),15):
                content+='<p>'+e(item['node'])+' · '+e(item['state'])+' · '+e(item['job_id'])+'</p>'
            content+=action(request,path,hidden('graph_read',body['id']),'Refresh graph')
        elif body['operation']=='graph_adaptation':
            content+=adaptation_content(request,path,result)
        elif body['operation'] in ('graph','bind_graph','authorize_nodes','revoke_node_authorization'):
            content+='<h2>Reviewed graph · '+e(result['state'])+' · objective '+e(result.get('objective_state','not reported'))+'</h2><p>Binding the plan authorizes no inference. Fixed-input pure-tool and knowledge operations can be separately authorized to advance when their reviewed dependencies are released. Model and media operations need their own exact review.</p>'
            if type(result.get('graph_revision')) is int:
                content+='<p>Graph revision '+str(result['graph_revision'])+'</p>'
            authority=result.get('authorization_overview')
            if isinstance(authority,dict) and isinstance(authority.get('state'),str) and all(
                    type(authority.get(key)) is int for key in ('current_grants','pending_nodes','nodes_requiring_review')):
                content+='<p role="status">Authorization: '+e(authority['state'].replace('_',' '))+'. Current grants: '+str(authority['current_grants'])+' of '+str(authority['pending_nodes'])+' pending nodes; exact review required: '+str(authority['nodes_requiring_review'])+'.</p>'
            if result.get('objective_waits'):
                content+='<p>Current branch waits (may overlap): '+e('; '.join(wait.replace('_',' ') for wait in result['objective_waits']))+'.</p>'
            if result.get('reconciliation_reason'):
                content+='<p role="status">Reconciliation: '+e(result['reconciliation_reason'].replace('_',' '))+'. Uncertain attempts cannot be replayed.</p>'
            if result.get('execution_history_erased'):
                content+='<p>Some retained attempts were erased. Historical states do not establish current execution or released evidence.</p>'
            if result.get('omitted_work'):
                content+='<p>Some original work was omitted or unavailable.</p>'
            if result.get('synthesis_history_unavailable'):
                content+='<p>Prior release unavailable. Continuation blocked.</p>'
            content += citation_section(result)
            if result.get('missing_citations'):
                content+='<p>Missing source citations · '+e(', '.join(result['missing_citations']))+'</p>'
            for part in rows(result.get('synthesis_parts',[]),8):
                if part.get('manifest_digest'):
                    content+='<p>Manifest SHA-256 '+e(part['manifest_digest'])+'</p>' 
                content+='<details><summary>'+e(part['node'])+' · '+e(part['finish_reason'])+' · '+e(part['prompt_tokens'])+' input and '+e(part['completion_tokens'])+' output tokens</summary><pre>'+e(part['text'])+'</pre><p>Receipt '+e(part['job_id'])+'</p></details>'
            if result.get('synthesis_output_limited'):
                content+='<p>Final synthesis reached its output token limit. In adaptive plans, select Final synthesis and propose a continuation. Accept the plan, then review the new local model, token budget and resources before authorizing.</p>'
            content+=link(workspace_path(workspace,'intelligence/'+body['id']+'/resources'),'Objective resources and budget ceilings')
            if result['state']=='bound':
                content+=action(request,path,hidden('adaptation_read',body['id']),'Adaptive plans, alternatives and immutable history')
            for node in rows(result['nodes'],15):
                final_node = node['id'] == (result.get('final_node_id') or 'finish')
                label = 'Final synthesis' if final_node else node['action']
                content+='<h3>'+e(node['id']+' · '+label+' · '+node.get('status_label',node['state']))+'</h3><p>'+e(node['objective'])+'</p>'
                if node.get('action')=='media' and node.get('job_id'):
                    content+='<p>'+e(neural_execution_label(node.get('neural_execution'),node['job_id']))+'</p>'
                    if node.get('neural_replacement_reason'):
                        content+='<p>Neural replacement: '+e(node['neural_replacement_reason'].replace('_',' '))+'</p>'
                content+='<p>Authorization: '+e(node.get('authorization_status',node.get('auto_authorization_state','not_authorized')).replace('_',' '))+'</p>'
                if node.get('join_notice'):
                    content += '<p role="status">' + e(node['join_notice']) + '</p>'
                if node.get('status_reason'):
                    content+='<p>'+e(node['status_reason'])+'</p>'
                content+='<p>Dependencies: '+e(', '.join(node['after']) or 'Planner release')+' · Output cap '+e(node['max_output'])+'</p>'
                if node.get('when'):
                    content+='<p>Condition: '+e(json.dumps(node['when']))+'</p>'
                if node.get('tool'):
                    content+='<p>Tool: '+e(node['tool'])+'</p>'
                if node.get('input') is not None:
                    content+='<pre>'+e(node['input'])+'</pre>'
                if result['state']=='bound':
                    authorization_fields=(hidden('id',body['id'])+hidden('actor_id',str(session.user_id))
                        +hidden('graph_root',body['id'])+hidden('graph_node',node['id'])+hidden('graph_digest',result['graph_digest']))
                    if (node['action'] in ('tool','knowledge') and not node.get('attempt_erased') and not node.get('job_id')
                            and not node.get('auto_authorized') and not node.get('cancellation_requested')
                            and node['state']!='cancelled'):
                        content+=action(request,path,authorization_fields+hidden('graph_authorize','yes')
                            +confirm('Authorize this exact fixed input and reviewed dependency identities for automatic execution?'),
                            'Authorize exact node')
                    if node.get('grant_revocable',node.get('auto_authorized')):
                        content+=action(request,path,authorization_fields+hidden('graph_revoke','yes')
                            +confirm('Revoke this node authorization and request cancellation of admitted work? Running effects may require reconciliation'),
                            'Revoke node authorization')
                if node.get('family'):
                    content+='<p>Media family: '+e(node['family'])+' · '+e(node.get('prompt',''))+'</p>'
                if node.get('skipped_dependencies'):
                    content+='<p>Skipped: '+e(', '.join(node['skipped_dependencies']))+'</p>'
                if node.get('unavailable_dependencies'):
                    content+='<p>Unavailable: '+e(', '.join(node['unavailable_dependencies']))+'</p>'
                if node.get('pending_dependencies'):
                    content+='<p>Pending: '+e(', '.join(node['pending_dependencies']))+'</p>'
                if node.get('uncertain_dependencies'):
                    content+='<p>Uncertain: '+e(', '.join(node['uncertain_dependencies']))+'</p>'
                if node.get('blocked_reason'):
                    content+='<p>Blocked: '+e(node['blocked_reason'])+'</p>'
                if node.get('attempt_erased'):
                    content+='<p>Erased attempt · Historical state: '+e(node.get('erased_attempt_state') or 'unknown')+'. No current job or reusable result.</p>'
                elif node.get('execution_state'):
                    content+='<p>Execution: '+e(node['execution_state'])+'</p>'
                if node.get('job_id'):
                    content+='<p>'+e(node['job_id'])+'</p>'
                if result['state']=='bound':
                    if not node.get('attempt_erased') and not node.get('cancellation_requested') and (not node.get('job_id') or node.get('state') in ('queued','running')):
                        cancel_fields=(hidden('id',body['id'])+hidden('graph_root',body['id'])+hidden('graph_node',node['id'])
                            +hidden('graph_digest',result['graph_digest'])+hidden('cancel_node','yes')
                            +confirm('Request cancellation of this exact node? In-flight work may require reconciliation'))
                        content+=action(request,path,cancel_fields,'Decline continuation and cancel node' if node.get('pending_continuation') else 'Cancel node')
                    if not final_node:
                        branch_fields=(hidden('id',body['id'])+hidden('graph_root',body['id'])+hidden('graph_node',node['id'])
                            +hidden('graph_digest',result['graph_digest'])+hidden('cancel_branch','yes')
                            +confirm('Cancel this specialist branch and dependent work? Final synthesis may still use other released evidence; in-flight work may require reconciliation'))
                        content+=action(request,path,branch_fields,'Cancel branch')
                if node['ready'] and not node.get('join_overflow') and not node.get('attempt_erased'):
                    content+=action(request,path,hidden('graph_root',body['id'])+hidden('graph_node',node['id'])
                        +hidden('graph_digest',result['graph_digest']),'Review exact node route')
            if result['state']=='review':
                content+=action(request,path,hidden('graph_bind',body['id'])+hidden('graph_digest',result['graph_digest'])
                    +confirm('Bind this exact plan without authorizing inference'),'Bind reviewed plan')
            content+=action(request,path,hidden('graph_read',body['id']),'Refresh graph')
        else:
            if result.get('strategy'):
                content+='<h2>'+e(result['strategy'])+'</h2><p>'+e(result.get('signal') or result.get('reason',''))+'</p>'
            if result.get('strategy')=='graph' and result.get('operation_kind')=='tool':
                node=result.get('node') or {}
                content+='<h3>Review exact '+e(node.get('action','tool'))+' operation · '+e(node.get('tool',''))+'</h3>'
                content+='<p>'+e(node.get('objective',''))+'</p>'
                content+='<pre>'+e(node.get('input',''))+'</pre>'
                content+='<p>Dependencies: '+e(', '.join(node.get('after',[])))+'</p>'
                if result.get('decision'):
                    content+=action(request,path,approval_fields(result['decision'],'tool','local_tool')
                        +confirm('Approve this exact tool or knowledge operation and its released dependencies'),
                        'Approve and queue exact operation')
            if result.get('strategy')=='graph' and result.get('operation_kind')=='media':
                node=result.get('node') or {}
                content+='<h3>Review registered media operation</h3><p>'+e(node.get('objective',''))+'</p>'
                content+='<p>Family: '+e(node.get('family',''))+' · Operation: '+e(node.get('prompt',''))+' · Seed: '+e(node.get('seed',0))+'</p>'
                content+='<p>Dependencies: '+e(', '.join(node.get('after',[])))+'</p>'
                if result.get('state')=='selection_required' and result.get('media_routes'):
                    route_options=[]
                    for route in rows(result['media_routes'],20):
                        label=' · '.join(str(route.get(key,'')) for key in ('model','revision','device','memory_mib'))
                        route_options.append((json.dumps(route,separators=(',',':')),label))
                    media_fields=hidden('id',body['id'])+hidden('graph_root',body['graph_root'])+hidden('graph_node',body['graph_node'])+hidden('graph_digest',body['graph_digest'])
                    media_fields+='<label>Registered deployment<select name="media_route" required><option value="">Choose a registered deployment</option>'
                    media_fields+=''.join('<option value="'+e(value)+'">'+e(label)+'</option>' for value,label in route_options)+'</select></label>'
                    if result.get('requires_source'):
                        media_fields+='<label>Private source version<select name="media_source_token" required><option value="">Choose a private source</option>'
                        media_fields+=''.join('<option value="'+e(item['token'])+'">'+e(item['title']+' · '+item['mime']+' · '+str(item['size'])+' bytes')+'</option>'
                            for item in rows(result.get('media_sources',[]),20))+'</select></label>'
                    else:
                        media_fields+=hidden('media_source_token','')
                    media_fields+='<label>Optional caption sidecar<select name="media_caption_source_token"><option value="">None</option>'
                    media_fields+=''.join('<option value="'+e(item['token'])+'">'+e(item['title']+' · '+item['mime']+' · '+str(item['size'])+' bytes')+'</option>'
                        for item in rows(result.get('caption_sources',[]),20))+'</select></label>'
                    if node.get('prompt')=='captions-stream':
                        media_fields+='<label>Completion window for this exact PCM operation (seconds)<input name="media_completion_seconds" type="number" min="60" max="3060" step="1" value="3060" required></label>'
                        media_fields+='<p>Supports finite PCM audio up to 600 seconds and 32 MiB. The exact preview binds every chunk, output limits and this completion window within the existing objective expiry.</p>'
                    content+=action(request,path,media_fields,'Preview exact media selection')
                elif result.get('state')=='eligible' and result.get('decision'):
                    selection=result.get('selection') or {}
                    route=selection.get('route') or {}
                    content+='<p>Deployment: '+e(route.get('model',''))+' · '+e(route.get('revision',''))+' · '+e(route.get('device',''))+'</p>'
                    content+='<p>Source: '+e((selection.get('source') or {}).get('title','No source (generation)'))+'</p>'
                    content+='<p>Caption sidecar: '+e((selection.get('caption') or {}).get('title','None'))+'</p>'
                    content+='<pre>'+e(json.dumps(selection,indent=2))+'</pre>'
                    content+='<p>Objective: '+e(body['graph_root'])+' · Node: '+e(body['graph_node'])+' · Graph: '+e(body['graph_digest'])+'</p>'
                    content+=action(request,path,approval_fields(result['decision'],'media','local_media')
                        +confirm('Authorize only this exact registered model, artifact, device, source versions, parameters, output constraints and resource ceiling until the displayed expiry. The controller may admit it when dependencies and resources are ready'),
                        'Authorize exact media operation')
                    content+=action(request,path,hidden('graph_root',body['graph_root'])+hidden('graph_node',body['graph_node'])
                        +hidden('graph_digest',body['graph_digest'])+hidden('id',body['id']),
                        'Change media selection')
                elif result.get('signal'):
                    content+='<p>'+e(result['signal'])+'</p>'
            for option in rows([x for x in result.get('routes',[]) if x.get('provider')!='local_tool'],64):
                content+='<h3>'+e(option['model'])+' · '+e(option['state'])+'</h3><p>'+e(option['reason'])+'</p>'
                if option['provider']=='local':
                    content+='<p>Context: '+e(option.get('context_state','unavailable'))+'</p>'
                    p=option.get('context_profile')
                    if p:
                        content+='<p>'+e(f"Advertised {p['advertised']} · configured {p['configured']} · loaded {p['loaded']} · usable {p['effective']} tokens · conservative input bound {option['context_input_bound']} · reserved output {option['context_output_reserved']} · remaining {option['context_remaining']} · registered output ceiling {option['registered_output_ceiling']}")+'</p>'
                content+='<pre>'+e(json.dumps({k:v for k,v in option.items() if k not in ('prompt','decision','binding')},indent=2))+'</pre>'
                if option.get('decision'):
                    if body.get('graph_root'):
                        review=record(option.get('model_review'))
                        selection=record(review.get('selection'))
                        if (review.get('workspace_id')!=workspace or review.get('actor_id')!=str(session.user_id)
                                or review.get('root_id')!=body['graph_root'] or review.get('request_id')!=body['id']
                                or review.get('node')!=body['graph_node'] or review.get('graph_digest')!=body['graph_digest']
                                or selection.get('action')!=option['provider'] or selection.get('prompt')!=option['prompt']):
                            bad_core()
                    fields=approval_fields(option['decision'],'model' if body.get('graph_root') else 'direct',option['provider'])
                    if option['provider']=='gemini':
                        fields+='<label><input type="checkbox" name="context_transfer" value="yes" required>Authorize transfer of this complete displayed payload and released evidence to this Gemini destination, including token counting</label>'
                    fields+=confirm('Authorize inference for this exact prompt, model, generation configuration and resource ceiling')
                    content+='<h4>Exact prompt and destination</h4><p>'+e(option.get('destination','Local registered deployment'))+'</p><pre>'+e(option['prompt'])+'</pre>'
                    content+=action(request,path,fields,'Authorize exact model operation' if body.get('graph_root') else 'Submit exact inference request')
            content+='<h2>Specialized services</h2>'+listing([e(x['name']+' · '+x['state']+' · '+x['reason']) for x in rows(result['capabilities'])])
            content+='<h2>Recent decisions</h2>'+listing([e(x['model']+' · '+x['id']+' · '+x['state']+' · '+x['created_at']
                +(' · root '+x['root_id']+' · revision '+str(x['revision']) if x.get('root_id') else '')
                +(' · joined '+', '.join(p['id'] for p in x['peers']) if x.get('peers') else ''))
                for x in rows(result['history'])])
            for root in sorted({x['root_id'] for x in result['history'] if x.get('root_id') and (x.get('budget') or {}).get('graph_requested')}):
                content+=action(request,path,hidden('graph_read',root),'Review graph '+root)
            for root in sorted({x['root_id'] for x in result['history'] if x.get('root_id')
                                and not (x.get('budget') or {}).get('stopped_at')}):
                content+=action(request,path,hidden('stop_root',root)
                    +confirm('Stop every branch of '+root+' including pending local and hosted work'),'Stop objective')
        return ui(request,'Objective routing',content,row=row)

    def gemini_context_enabled():
        return gemini_chat_enabled() and enabled('THINKFRAME_GEMINI_CONTEXT_ENABLED')

    @app.get('/app/workspaces/{workspace_id}/gemini-context')
    async def gemini_context_page(request: Request,workspace_id: UUID):
        if not gemini_context_enabled():
            raise HTTPException(404,'Gemini context disabled')
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        path=workspace_path(workspace_id,'gemini-context')
        content='<p>Preview only your private documents and memories. Shared workspace content is excluded. Preview does not contact Gemini. Confirming copies the shown excerpts into a durable hosted prompt; deleting the original source will not delete that copy.</p>'
        content+=action(request,path+'/preview',hidden('id',str(uuid4()))
            +select('Execution','mode',('objective','chat','agent'))+area('Message or task','prompt',2000)
            +'<p>Chat accepts 2,000 UTF-8 bytes. Adaptive objectives and legacy drafts accept 400 bytes for the task plus private context.</p>'
            +'<label>Private document search (optional)<input name="document_query" maxlength="256"></label>'
            +select("Document retrieval","method",("text","vector","hybrid"))
            +'<label>Optional collection name<input name="collection" maxlength="80"></label>'
            +'<p>Vector and hybrid search require local embeddings. Leave collection blank to search all your private documents.</p>'
            +select('Include recent private memories' ,'use_memories',('no','yes'))
            +input_box('Maximum output tokens','max_output',256,kind='number',min_value=1,max_value=512),'Preview exact prompt')
        return ui(request,'Gemini private context',content,row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-context/{operation}')
    async def gemini_context_action(request: Request,workspace_id: UUID,operation: str):
        if not gemini_context_enabled():
            raise HTTPException(404,'Gemini context disabled')
        operation=choice(operation,('preview','submit'))
        values=await read_form(request,max_bytes=16384)
        keys=('id','mode','prompt','document_query','use_memories','max_output','collection','method')
        exact(values,*keys,*(() if operation=='preview' else ('digest','confirm')))
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        workspace,identifier=str(workspace_id),uid(values['id'])
        mode=choice(values['mode'],('objective','chat','agent'))
        search=values['document_query'].strip()
        method=choice(values['method'],('text','vector','hybrid'))
        collection=values['collection'].strip()
        if not search and (collection or method!='text'):
            invalid()
        memories=choice(values['use_memories'],('yes','no'))=='yes'
        if len(search)>256 or not (search or memories):
            invalid()
        maximum=integer(values['max_output'],1,512)
        payload={'operation':'context_'+operation,'workspace_id':workspace,'id':identifier,
            'mode':mode,'prompt':text(values['prompt'],400 if mode!='chat' else 2000),
            'max_output':maximum,'document_query':search or None,'use_memories':memories,
            'collection':collection or None,'method':method}
        if operation=='submit':
            if values['confirm']!='yes' or not re.fullmatch(r'[0-9a-f]{64}',values['digest']):
                invalid()
            payload.update(digest=values['digest'],consent=True)
            check_gemini_run(await invoke(session,'POST','/v1/gemini/chats',payload),workspace,session,identifier)
            suffix='gemini-agents' if mode=='agent' else 'gemini-chat'
            return redirect(workspace_path(workspace,suffix+'/'+identifier))
        preview=bound(await invoke(session,'POST','/v1/gemini/chats',payload),workspace,identifier)
        if (preview.get('actor_id')!=str(session.user_id) or preview.get('mode')!=mode
                or not isinstance(preview.get('prompt'),str) or not 1<=len(preview['prompt'].encode())<=4000
                or not isinstance(preview.get('model_id'),str)
                or not re.fullmatch(r'models/[a-zA-Z0-9._-]{1,193}',preview['model_id'])
                or not isinstance(preview.get('digest'),str) or not re.fullmatch(r'[0-9a-f]{64}',preview['digest'])
                or preview.get('max_output')!=(min(maximum,256) if mode!='chat' else maximum)):
            bad_core()
        documents=rows(preview.get('documents'),4)
        memory_ids=preview.get('memory_ids')
        if (not isinstance(memory_ids,list) or len(memory_ids)>2 or (not documents and not memory_ids)
                or (not search and documents) or (not memories and memory_ids)):
            bad_core()
        for document in documents:
            uid(document.get('document_id'),upstream=True)
            if (not isinstance(document.get('revision'),str) or not re.fullmatch(r'[0-9a-f]{64}',document['revision'])
                    or type(document.get('ordinal')) is not int or not 0<=document['ordinal']<=511):
                bad_core()
        for memory in memory_ids:
            uid(memory,upstream=True)
        content='<p>No inference has been requested. Review the exact saved and outgoing provider prompt below.</p>'
        content+='<p>Model: '+e(preview['model_id'])+' · Maximum output tokens: '+e(preview['max_output'])+' · Retrieval: '+e(method)+' · '+str(len(documents))+' document excerpts · '+str(len(memory_ids))+' memories</p>'
        if documents or memory_ids:
            sources=['Document '+e(d['document_id'])+' · rev '+e(d['revision'][:12])+'… · chunk '+str(d['ordinal']) for d in documents]+['Memory '+e(m) for m in memory_ids]
            content+='<details><summary>Attributed private sources</summary>'+listing(sources)+'</details>'
        content+='<pre>'+e(preview['prompt'])+'</pre><p>Request ID: '+e(identifier)+'</p>'
        fields=''.join(hidden(key,values[key]) for key in keys)+hidden('digest',preview['digest'])
        content+=action(request,workspace_path(workspace,'gemini-context/submit'),fields
            +confirm('I authorize sending and saving this exact private-context prompt with Gemini'),'Confirm and queue')
        content+='<p>'+link(workspace_path(workspace,'gemini-context'),'Discard preview')+'</p>'
        return ui(request,'Review Gemini context',content,row=row)

    def check_gemini_run(value, workspace, session, identifier=None):
        result=bound(value,workspace,identifier)
        if (result.get('kind')!='gemini_chat' or result.get('actor_id')!=str(session.user_id)
                or result.get('state') not in STATES
                or result.get('answer_state') not in {'not_available','accounting_pending','available'}
                or not isinstance(result.get('model_id'),str)
                or not re.fullmatch(r'models/[a-zA-Z0-9._-]{1,193}',result['model_id'])):
            bad_core()
        if result['answer_state']=='available':
            usage=record(result.get('usage'))
            if (result['state']!='succeeded' or not isinstance(result.get('answer'),str)
                    or len(result['answer'].encode())>12000 or usage.get('cost_status')!='zero_verified'
                    or any(type(usage.get(k)) is not int or usage[k]<0 for k in ('input_tokens','output_tokens','total_tokens'))
                    or usage['total_tokens']<usage['input_tokens']+usage['output_tokens']):
                bad_core()
        elif result.get('answer') is not None or result.get('usage') is not None:
            bad_core()
        return result

    def released_metrics(entry):
        if entry['answer_state']!='available':
            bad_core()
        usage=entry['usage']
        values=[e(usage['input_tokens'])+' input tokens',e(usage['output_tokens'])+' output tokens',
                e(usage['total_tokens'])+' total tokens','Zero cost independently verified']
        def duration(value):
            if type(value) is not int or value<0:
                bad_core()
            return e(value)+' ms'
        if entry.get('queue_to_answer_ms') is not None:
            values.append(duration(entry['queue_to_answer_ms'])+' from queue to answer')
        if entry.get('timing') is not None:
            timing=record(entry['timing'])
            values.append(duration(timing.get('first_delta_ms'))+' to first text')
            values.append(duration(timing.get('stream_ms'))+' streaming')
            if timing.get('finish_reason')=='length':
                values.append('Output limit reached')
        if entry.get('receipt') is not None:
            receipt=record(entry['receipt'])
            if receipt.get('request_id')!=entry['id']:
                bad_core()
            values.append('Receipt '+e(uid(receipt.get('id'),upstream=True)))
            values.append(duration(receipt.get('release_delay_ms'))+' from answer to release')
        return '<p>'+' · '.join(values)+'</p>'

    async def gemini_chat_read(session,workspace,identifier):
        return check_gemini_run(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'read','workspace_id':workspace,'id':identifier}),workspace,session,identifier)

    @app.get('/app/workspaces/{workspace_id}/gemini-chat')
    async def gemini_chat_page(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        path=workspace_path(workspace,'gemini-chat')
        if not gemini_chat_enabled():
            return ui(request,'Gemini chat','<p role="status">Hosted Gemini chat is disabled. No prompts are dispatched.</p>'
                +link(workspace_path(workspace,'ai-settings'),'Connection settings'),row=row)
        records=rows(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'list','workspace_id':workspace},array=True),10)
        content='<p>Uses only your explicitly authorized Gemini connection and configured model. Replies are withheld until independent zero-cost evidence is recorded. No paid fallback or automatic retry.</p>'
        content+='<p>'+link(workspace_path(workspace,'gemini-capacity'),'Read hosted dispatch policy')+'</p>'
        if row['role']!='viewer':
            content+=route_controls(request,workspace)
            content+='<p>Objectives up to 2,400 bytes may begin with a planning call. You approve each subsequent request individually.</p>'
            content+=action(request,path,hidden('id',str(uuid4()))+importer(workspace_id)+area('Prompt','prompt',4000)
                +input_box('Maximum output tokens','max_output',256,kind='number',min_value=1,max_value=512)
                +'<fieldset><legend>Optional aggregate hosted ceilings</legend><label>Input tokens<input type="number" name="aggregate_input_limit" min="1" max="3999996" step="1"></label><label>Input plus output tokens<input type="number" name="aggregate_total_limit" min="2" max="4001280" step="1"></label><p>Leave blank for the model-derived ceiling. New objectives only, not long direct prompts or local recovery.</p></fieldset>'
                +confirm('Send this prompt to Google Gemini using my authorized connection'),'Submit Gemini prompt')
        items=[]
        for value in records:
            item=check_gemini_run(value,workspace,session)
            items.append(link(path+'/'+item['id'],item['state'].replace('_',' '))+' · '+e(item['answer_state'].replace('_',' ')))
        content+='<h2>Recent Gemini runs</h2>'+listing(items)+link(workspace_path(workspace,'ai-settings'),'Connection settings')
        content+='<h2>Retained objective activity</h2><p>Inspect activity by the original objective ID. This does not replay a request or restore expired content.</p>'
        content+=action(request,workspace_path(workspace,'gemini-objective-recovery'),input_box('Objective ID','root_id',limit=36),'Inspect retained group')
        content+='<p>'+link(workspace_path(workspace,'gemini-compare'),'Compare saved verified answers')+'</p>'
        if gemini_context_enabled() and row['role']!='viewer':
            content+='<p>'+link(workspace_path(workspace,'gemini-context'),'Preview private context for a new request')+'</p>'
        return ui(request,'Gemini chat',content,row=row)

    @app.get('/app/workspaces/{workspace_id}/gemini-capacity')
    async def gemini_capacity_page(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        view=record(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'hosted_capacity','workspace_id':workspace}))
        status=view.get('scope_status')
        if (view.get('workspace_id'),view.get('actor_id'))!=(workspace,str(session.user_id)) or (
                view.get('one_in_flight') is not True or type(view.get('enforced')) is not bool or
                status not in ('inactive','expired','missing','blocked','configured') or
                view['enforced']!=(status!='inactive') or
                view['enforced']!=(view.get('policy_valid_until') is not None) or
                any(type(view.get(k)) is not int or view[k]<0 for k in ('revision','own_claimed','own_uncertain'))):
            bad_core()
        content='<p>Hosted work remains single-flight per actor and workspace. This read-only snapshot does not authorize execution.</p>'
        content+='<p>Revision '+e(view['revision'])+' · '+e(status)+'</p>'
        if view.get('policy_valid_until'):
            content+='<p>Policy valid until '+e(view['policy_valid_until'])+'</p>'
        content+='<p>Your workspace: '+e(view['own_claimed'])+' claimed · '+e(view['own_uncertain'])+' uncertain</p>'
        content+='<p>Uncertain effects occupy capacity until independent reconciliation. Existing quota and consent checks remain mandatory.</p>'
        return ui(request,'Hosted dispatch policy',content+link(workspace_path(workspace,'gemini-chat'),'Return to Gemini chat'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-chat')
    async def gemini_chat_submit(request: Request,workspace_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        values=await read_form(request,max_bytes=16384)
        caps = {key:integer(values[key],minimum,maximum) for key,minimum,maximum in (
            ('aggregate_input_limit',1,3999996),('aggregate_total_limit',2,4001280)) if values.get(key)}
        exact(values,'id','prompt','max_output','confirm',*(key for key in ('aggregate_input_limit','aggregate_total_limit') if key in values))
        if values['confirm']!='yes':
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        workspace,identifier=str(workspace_id),uid(values['id'])
        payload={'operation':'submit','workspace_id':workspace,'id':identifier,
            'prompt':text(values['prompt'],4000),'max_output':integer(values['max_output'],1,512),'consent':True}
        if len(payload['prompt'].encode())<=2400:
            payload.update(operation='objective_start',task=payload.pop('prompt'),**caps)
            view=record(await invoke(session,'POST','/v1/gemini/chats',payload))
            if (view.get('workspace_id'),view.get('actor_id'),view.get('root_id'),view.get('task')) != (
                    workspace,str(session.user_id),identifier,payload['task']):
                bad_core()
        else:
            if caps:
                invalid()
            check_gemini_run(await invoke(session,'POST','/v1/gemini/chats',payload),workspace,session,identifier)
        return redirect(workspace_path(workspace,'gemini-chat/'+identifier))

    async def retained_objective(session,workspace,identifier):
        view=record(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'objective_recovery','workspace_id':workspace,'root_id':identifier}))
        if (view.get('workspace_id'),view.get('actor_id'),view.get('root_id'))!=(workspace,str(session.user_id),identifier):
            bad_core()
        status=view.get('root_status')
        entries=rows(view.get('entries'),4)
        ids=set()
        nodes=set()
        for entry in entries:
            key=uid(entry.get('id'),upstream=True)
            node=entry.get('node')
            if (not isinstance(node,str) or not re.fullmatch('[a-z][a-z0-9_-]{0,23}',node)
                    or key in ids or node in nodes or entry.get('state') not in STATES
                    or entry.get('answer_state') not in ('available','not_available','accounting_pending')):
                bad_core()
            ids.add(key);nodes.add(node)
            tokens=entry.get('released_output_tokens')
            if ((entry['answer_state']=='available') != (tokens is not None)
                    or tokens is not None and (type(tokens) is not int or not 1<=tokens<=512 or entry['state']!='succeeded')
                    or entry.get('receipt_id') is not None and entry['answer_state']!='available'):
                bad_core()
            if entry.get('receipt_id') is not None:
                uid(entry['receipt_id'],upstream=True)
        if not entries or status not in ('retained','unavailable') or (identifier in ids)!=(status=='retained'):
            bad_core()
        return view,entries

    @app.post('/app/workspaces/{workspace_id}/gemini-objective-recovery')
    async def gemini_recovery_search(request: Request,workspace_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        await access(request,workspace_id)
        values=await read_form(request)
        exact(values,'root_id')
        return redirect(workspace_path(workspace_id,'gemini-objective-recovery/'+uid(values['root_id'])))

    @app.get('/app/workspaces/{workspace_id}/gemini-objective-recovery/{root_id}')
    async def gemini_recovery_page(request: Request,workspace_id: UUID,root_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(root_id)
        view,entries=await retained_objective(session,workspace,identifier)
        content='<p>Objective '+e(identifier)+' · root '+e(view['root_status'])+'</p>'
        content+='<p>Only independently retained request metadata is shown. No request is replayed, and no expired root content is restored.</p>'
        content+=listing([link(workspace_path(workspace,'gemini-chat/'+item['id']),item['node'])
            +' · '+e(item['state'])+' · '+e(item['answer_state'])+' · expires '+e(item['expires_at'])
            +(' · receipt '+e(item['receipt_id']) if item.get('receipt_id') else '')
            +(' · '+e(item['released_output_tokens'])+' verified output tokens' if item.get('released_output_tokens') else '')
            for item in entries])
        eligible=[item for item in entries if item['answer_state']=='available' and item.get('receipt_id')]
        if eligible and durable_local_available() and row['role']!='viewer':
            fields=hidden('id',str(uuid4()))+area('New local objective','objective',400)
            for index in range(3):
                fields+=('<label>Evidence '+str(index+1)+'<select name="source'+str(index+1)+'"'+
                    (' required' if index==0 else '')+'><option value="">Select retained answer</option>'+
                    ''.join('<option value="'+e(item['id'])+'">'+e(item['node']+' · '+item['id'])+'</option>' for item in eligible)+
                    '</select></label>')
            content+='<h2>New local objective</h2><p>Choose up to three retained verified answers. No hosted request is replayed. Review the exact local copy before consenting.</p>'
            content+=action(request,workspace_path(workspace,'gemini-objective-recovery/'+identifier+'/preview'),fields,'Preview local evidence')
        if all(item['state'] in ('succeeded','failed','cancelled') and item['answer_state']!='accounting_pending' for item in entries):
            content+=action(request,workspace_path(workspace,'gemini-objective-recovery/'+identifier+'/forget'),
                hidden('ids',','.join(item['id'] for item in entries))
                +confirm('Permanently remove these displayed retained requests. Accounting and audit evidence remain.'),
                'Forget retained objective group')
        return ui(request,'Retained objective activity',content+link(workspace_path(workspace,'gemini-chat'),'Return to Gemini chat'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-objective-recovery/{root_id}/preview')
    @app.post('/app/workspaces/{workspace_id}/gemini-objective-recovery/{root_id}/recover')
    async def gemini_recovery_copy(request: Request,workspace_id: UUID,root_id: UUID):
        if not gemini_chat_enabled() or not durable_local_available():
            raise HTTPException(404,'Local recovery unavailable')
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        values=await read_form(request)
        workspace,root=str(workspace_id),str(root_id)
        final=request.url.path.endswith('/recover')
        if final:
            exact(values,'id','objective','sources','digest','confirm')
            if values['confirm']!='yes' or not re.fullmatch('[0-9a-f]{64}',values['digest']):
                invalid()
            ids=[uid(item) for item in values['sources'].split(',')]
        else:
            exact(values,'id','objective','source1','source2','source3')
            ids=[uid(values[key]) for key in ('source1','source2','source3') if values[key]]
        identifier,goal=uid(values['id']),text(values['objective'],400)
        if not 1<=len(ids)<=3 or len(set(ids))!=len(ids):
            invalid()
        _,entries=await retained_objective(session,workspace,root)
        eligible={item['id']:item['receipt_id'] for item in entries if item['answer_state']=='available' and item.get('receipt_id')}
        if not set(ids)<=eligible.keys():
            raise HTTPException(409,'Retained receipt unavailable')
        result=record(await invoke(session,'POST','/v1/local/runs',{
            'operation':'released_evidence' if final else 'evidence_preview','id':identifier,
            'workspace_id':workspace,'recovery_root':root,'sources':ids,'objective':goal,'consent':final,
            **({'digest':values['digest']} if final else {})}))
        if (result.get('workspace_id'),result.get('actor_id'),result.get('id'))!=(workspace,str(session.user_id),identifier):
            bad_core()
        prompt=result.get('prompt')
        if not isinstance(prompt,str) or len(prompt.encode())>2000:
            bad_core()
        evidence=record(decode_execution_json(prompt))
        if (evidence.get('objective'),evidence.get('recovery_root'))!=(goal,root):
            bad_core()
        refs=rows(evidence.get('sources'),3)
        if [item.get('id') for item in refs]!=ids or any(item.get('receipt_id')!=eligible[item['id']] for item in refs):
            bad_core()
        if final:
            if result.get('kind')!='local_chat' or result.get('mode')!='team' or result.get('max_output')!=512:
                bad_core()
            return redirect(workspace_path(workspace,'local-runs/'+identifier))
        digest=result.get('digest')
        if not isinstance(digest,str) or not re.fullmatch('[0-9a-f]{64}',digest):
            bad_core()
        content='<p>The separately saved copy has local retention and is not deleted automatically with the hosted source. No data is sent to Gemini.</p><pre>'+e(prompt)+'</pre>'
        content+=action(request,workspace_path(workspace,'gemini-objective-recovery/'+root+'/recover'),
            hidden('id',identifier)+hidden('objective',goal)+hidden('sources',','.join(ids))+hidden('digest',digest)
            +confirm('Authorize this exact copy and a new local team run'),'Queue local recovery')
        return ui(request,'Review retained evidence',content,row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-objective-recovery/{root_id}/forget')
    async def gemini_recovery_forget(request: Request,workspace_id: UUID,root_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        session,row=await access(request,workspace_id)
        values=await read_form(request)
        exact(values,'ids','confirm')
        ids=[uid(value) for value in values['ids'].split(',')]
        if values['confirm']!='yes' or not 1<=len(ids)<=4 or len(set(ids))!=len(ids):
            invalid()
        result=record(await invoke(session,'POST','/v1/gemini/chats',{
            'operation':'objective_forget','workspace_id':str(workspace_id),'root_id':str(root_id),'ids':ids,'consent':True}))
        if result.get('removed') is not True:
            bad_core()
        return redirect(workspace_path(workspace_id,'gemini-chat'))

    @app.get('/app/workspaces/{workspace_id}/gemini-chat/{run_id}')
    async def gemini_chat_detail(request: Request,workspace_id: UUID,run_id: UUID):
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(run_id)
        result=await gemini_chat_read(session,workspace,identifier)
        path=workspace_path(workspace,'gemini-chat/'+identifier)
        content='<p role="status">Execution: '+e(result['state'].replace('_',' '))+' · Answer: '+e(result['answer_state'].replace('_',' '))+'</p>'
        content+='<p>Model: '+e(result['model_id'])+'</p><h2>Prompt</h2><pre>'+e(result['prompt'])+'</pre>'
        if (gemini_chat_enabled() and '"schema":"thinkframe.objective.v1"' in result['prompt']
                and '"root":"'+identifier+'"' in result['prompt']):
            view=record(await invoke(session,'POST','/v1/gemini/chats',
                {'operation':'objective_read','workspace_id':workspace,'root_id':identifier}))
            if (view.get('workspace_id'),view.get('actor_id'),view.get('root_id')) != (
                    workspace,str(session.user_id),identifier):
                bad_core()
            content+='<h2>Objective · '+e(view['status'])+'</h2><p>'+e(view['task'])+'</p>'
            content+='<p>'+link(workspace_path(workspace,'gemini-objective-recovery/'+identifier),'Inspect retained group')+'</p>'
            if view.get('budget') is not None:
                budget=record(view['budget'])
                if any(type(budget.get(k)) is not int for k in ('limit','reserved','released','support_limit','support_reserved')) or not (0<=budget['released']<=budget['reserved']<=budget['limit']<=1280 and 0<=budget['support_reserved']<=budget['support_limit']<=768 and 1<=budget['limit']-budget['support_limit']<=512):
                    bad_core()
                content+='<p>Output ceiling '+e(budget['limit'])+' · '+e(budget['reserved'])+' reserved · '+e(budget['released'])+' verified. Support '+e(budget['support_reserved'])+' / '+e(budget['support_limit'])+'</p>'
            if view.get('token_budget') is not None:
                tokens=record(view['token_budget'])
                keys=('input_limit','total_limit','input_reserved','total_reserved','input_charged','total_charged','verified_input','verified_total','reservations','unsettled')
                if ((tokens.get('workspace_id'),tokens.get('actor_id'),tokens.get('root_id'))!=(workspace,str(session.user_id),identifier)
                        or any(type(tokens.get(k)) is not int or not 0<=tokens[k]<=4001280 for k in keys)
                        or not 1<=tokens['total_limit']-tokens['input_limit']<=1280
                        or not 0<=tokens['verified_input']<=tokens['input_charged']<=tokens['input_reserved']<=tokens['total_reserved']
                        or not 0<=tokens['verified_total']<=tokens['total_charged']<=tokens['total_reserved']
                        or not 0<=tokens['unsettled']<=tokens['reservations']<=4
                        or type(tokens.get('within_limit')) is not bool
                        or tokens['within_limit']!=(tokens['input_charged']<=tokens['input_limit'] and tokens['total_charged']<=tokens['total_limit'])):
                    bad_core()
                content+='<p>Shared input '+e(tokens['input_charged'])+' / '+e(tokens['input_limit'])+' tokens. Shared total '+e(tokens['total_charged'])+' / '+e(tokens['total_limit'])+'. Verified total '+e(tokens['verified_total'])+'; '+e(tokens['unsettled'])+' conservatively charged reservations.</p>'
            if view.get('reason')=='budget_unavailable':
                content+='<p role="status">Shared token budget or verified profile unavailable. No new dispatch authorized.</p>'
            released={}
            for step in rows(view['steps'],4):
                child=check_gemini_run(step.get('run'),workspace,session)
                if child['model_id']!=result['model_id']:
                    bad_core()
                content+='<p>'+link(workspace_path(workspace,'gemini-chat/'+child['id']),step['role'])+' · '+e(child['answer_state'])+'</p>'
                if child['answer_state']=='available':
                    released[child['id']]=step['node']
                if child['id']!=identifier and step['node']=='answer' and child['answer_state']=='available':
                    content+='<pre>'+e(child['answer'])+'</pre>'
            if row['role']!='viewer' and (view['status'] in ('waiting','ready') or view.get('reason')=='budget_unavailable'):
                content+=action(request,path+'/stop',confirm('Stop this entire objective permanently and request cancellation of active work'),'Stop objective')
            if view.get('next') and row['role']!='viewer':
                proposal=record(view['next'])
                if (proposal.get('model_id')!=result['model_id'] or not re.fullmatch('[a-f0-9]{64}',proposal['digest'])
                        or len(proposal['prompt'].encode())>4000):
                    bad_core()
                references=proposal.get('sources',[])
                if (not isinstance(references,list) or len(references)>3 or
                    any(not isinstance(ref,str) or ref not in released for ref in references) or
                    len(references)!=len(set(references))):
                    bad_core()
                if references:
                    content+='<p>Uses released excerpts from '+e(', '.join(released[k] for k in references))+'</p>'
                content+='<h3>Proposed request · '+e(proposal['role'])+'</h3><pre>'+e(proposal['prompt'])+'</pre>'
                content+=action(request,path+'/advance',hidden('digest',proposal['digest'])
                    +confirm('Authorize this Gemini request up to '+str(proposal['max_output'])+' tokens'),'Queue next request')
                pair=view.get('siblings')
                if pair is not None:
                    if (not isinstance(pair,dict) or set(pair)!={'revision','children'}
                            or type(pair['revision']) is not int or not 1<=pair['revision']<=2147483646
                            or not isinstance(pair['children'],list) or len(pair['children'])!=2
                            or pair['children'][0]!=proposal):
                        bad_core()
                    fields=hidden('revision',str(pair['revision']))
                    for index,child in enumerate(pair['children']):
                        if (not isinstance(child,dict) or not isinstance(child.get('prompt'),str)
                                or not 1<=len(child['prompt'].encode())<=4000
                                or child.get('role') not in ('analyze','outline','critique','compose','chat')
                                or child.get('model_id')!=result['model_id']
                                or type(child.get('max_output')) is not int or not 1<=child['max_output']<=256
                                or not isinstance(child.get('digest'),str) or not re.fullmatch('[a-f0-9]{64}',child['digest'])
                                or not isinstance(child.get('sources'),list) or len(child['sources'])>3
                                or any(not isinstance(source,str) or source not in released for source in child['sources'])):
                            bad_core()
                        identifier=uid(child.get('id'),upstream=True)
                        fields+=hidden('id'+str(index),identifier)+hidden('digest'+str(index),child['digest'])
                        fields+='<h4>'+e(child['role'])+' · up to '+e(child['max_output'])+' tokens</h4><pre>'+e(child['prompt'])+'</pre>'
                        fields+='<label><input type="checkbox" name="consent'+str(index)+'" value="yes" required>Authorize this exact specialist request</label>'
                    content+='<h3>Optional specialist pair</h3><p>Both requests require separate consent and current independent operator policy.</p>'
                    content+=action(request,path+'/siblings',fields,'Authorize both requests')
        if result['answer_state']=='available':
            content+='<h2>Released response</h2><pre>'+e(result['answer'])+'</pre>'+released_metrics(result)
            if gemini_chat_enabled() and row['role']!='viewer':
                content+='<p>Continue this turn with bounded prior prompt and answer excerpts saved in the new request.</p>'
                content+=action(request,path+'/continue',hidden('id',str(uuid4()))+area('New message','prompt',2000)
                    +input_box('Maximum output tokens','max_output',256,kind='number',min_value=1,max_value=512)
                    +hidden('confirm','yes'),'Review continuation')
        elif result['answer_state']=='accounting_pending':
            content+='<p>The response is held privately until an independent cost receipt is recorded. Refresh this page to check release status.</p>'
        if (row['role']!='viewer' and gemini_chat_enabled()
                and (result['answer_state']=='available' or result['state']=='failed')):
            content+='<p>'+link(path+'/routes','Review separately authorized Gemini models')+'</p>'
            content+=action(request,path+'/edit',hidden('id',str(uuid4()))
                +'<label>Edited prompt<textarea name="prompt" maxlength="4000" required>'+e(result['prompt'])+'</textarea></label>'
                +input_box('Maximum output tokens','max_output',result['max_output'],kind='number',min_value=1,max_value=512)
                +hidden('confirm','yes'),'Review edited turn')
        if result.get('error_code'):
            content+='<p role="alert">'+e(result['error_code'])+'</p>'
        if result['state'] not in TERMINAL or result['answer_state']=='accounting_pending':
            content+=panel(path)
        if result['state'] not in TERMINAL:
            content+=action(request,path+'/cancel',confirm('Cancel this Gemini run'),'Cancel')
        else:
            if (gemini_chat_enabled() and row['role']!='viewer'
                    and result['state'] in ('succeeded','failed','cancelled')
                    and result['answer_state']!='accounting_pending'):
                content+=action(request,path+'/regenerate',hidden('id',str(uuid4()))
                    +hidden('confirm','yes'),'Review regeneration')
            content+=action(request,path+'/forget',confirm('Remove this prompt and any saved answer; accounting evidence is retained'),'Forget run')
        return ui(request,'Gemini run',content+'<p>'+link(path,'Refresh status')+'</p>'+link(workspace_path(workspace,'gemini-chat'),'Back to Gemini chat'),row=row)

    @app.get('/app/workspaces/{workspace_id}/gemini-chat/{run_id}/events')
    async def gemini_chat_events(request: Request,workspace_id: UUID,run_id: UUID):
        async def load():
            session,_=await access(request,workspace_id)
            return await gemini_chat_read(session,str(workspace_id),str(run_id))
        return await streams.response(request,load,kind="gemini")

    @app.get('/app/workspaces/{workspace_id}/gemini-chat/{run_id}/routes')
    async def gemini_routes(request: Request,workspace_id: UUID,run_id: UUID):
        session,row=await access(request,workspace_id)
        if not gemini_chat_enabled() or row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        workspace,identifier=str(workspace_id),str(run_id)
        source=await gemini_chat_read(session,workspace,identifier)
        priority=choice(request.query_params.get('priority','bound'),('bound','first','elapsed','tokens','completion'))
        view=record(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'routes','priority':priority,'workspace_id':workspace,'source_id':identifier}))
        if view.get('priority')!=priority:
            bad_core()
        if (view.get('workspace_id'),view.get('actor_id'),view.get('source_id'),view.get('prompt'),view.get('max_output'))!=(
                workspace,str(session.user_id),identifier,source['prompt'],source['max_output']):
            bad_core()
        path=workspace_path(workspace,'gemini-chat/'+identifier)
        content='<p>Review the saved prompt and model before sending another independent request.</p>'
        content+='<p>Order by '+ ' · '.join(link(path+'/routes?priority='+k,label) for k,label in (
            ('bound','Input bound'),('first','Time to first text'),('elapsed','Stream duration'),
            ('tokens','Settled tokens'),('completion','Lowest truncation rate')))+'</p>'
        content+='<p>Using '+e(priority)+' with up to 24 released responses in the last day at the same output limit and half to twice the prompt size. Performance ranking requires three observations.</p>'
        content+='<pre>'+e(source['prompt'])+'</pre><p>Output limit '+e(source['max_output'])+' tokens</p>'
        options=rows(view.get('options'),32)
        if not options:
            content+='<p>No alternative has a current grant and sufficient capacity for this prompt.</p>'
        for option in options:
            model=option.get('model_id')
            digest=option.get('digest')
            if (not isinstance(model,str) or not re.fullmatch(r'models/[a-zA-Z0-9._-]{1,193}',model)
                    or not isinstance(digest,str) or not re.fullmatch('[0-9a-f]{64}',digest)
                    or any(type(option.get(k)) is not int or option[k]<0
                           for k in ('remaining_requests','input_bound','samples'))):
                bad_core()
            content+='<h2>'+e(model)+'</h2><p>Input bound '+e(option['input_bound'])+' tokens · '+e(option['remaining_requests'])+' account requests remaining</p>'
            if option['samples']:
                content+='<p>'+e(option['samples'])+' released samples · median first text '+e(option['median_first_ms'])+' ms · median stream '+e(option['median_ms'])+' ms</p>'
                content+='<p>Median settled tokens '+e(option['median_tokens'])+' · output limit reached '+e(option['length_stops'])+' times</p>'
            content+=action(request,path+'/reroute',hidden('id',str(uuid4()))+hidden('model_id',model)
                +hidden('digest',digest)+confirm('Authorize this prompt with '+model),'Queue alternate request')
        return ui(request,'Eligible Gemini routes',content+link(path,'Return to saved turn'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-chat/{run_id}/{operation}')
    async def gemini_chat_action(request: Request,workspace_id: UUID,run_id: UUID,operation: str):
        operation=choice(operation,('cancel','forget','regenerate','continue','edit','advance','siblings','stop','reroute'))
        values=await read_form(request)
        if operation=='stop':
            exact(values,'confirm')
            if values['confirm']!='yes':
                invalid()
            session,row=await access(request,workspace_id)
            if not gemini_chat_enabled() or row['role']=='viewer':
                raise HTTPException(403,'Forbidden')
            view=record(await invoke(session,'POST','/v1/gemini/chats',{'operation':'objective_stop',
                'workspace_id':str(workspace_id),'root_id':str(run_id)}))
            if (view.get('workspace_id'),view.get('actor_id'),view.get('root_id'),view.get('reason')) != (
                    str(workspace_id),str(session.user_id),str(run_id),'stopped'):
                bad_core()
            return redirect(workspace_path(str(workspace_id),'gemini-chat/'+str(run_id)))
        if operation=='siblings':
            exact(values,'revision','id0','id1','digest0','digest1','consent0','consent1')
            children=[]
            for index in ('0','1'):
                if values['consent'+index]!='yes' or not re.fullmatch('[a-f0-9]{64}',values['digest'+index]):
                    invalid()
                children.append({'id':uid(values['id'+index]),'digest':values['digest'+index],'consent':True})
            if children[0]['id']==children[1]['id'] or children[0]['digest']==children[1]['digest']:
                invalid()
            session,row=await access(request,workspace_id)
            if not gemini_chat_enabled() or row['role']=='viewer':
                raise HTTPException(403,'Forbidden')
            await invoke(session,'POST','/v1/gemini/chats',{'operation':'objective_siblings',
                'workspace_id':str(workspace_id),'root_id':str(run_id),
                'revision':integer(values['revision'],1,2147483646),'children':children})
            return redirect(workspace_path(str(workspace_id),'gemini-chat/'+str(run_id)))
        if operation=='advance':
            exact(values,'confirm','digest')
            if values['confirm']!='yes' or not re.fullmatch('[a-f0-9]{64}',values['digest']):
                invalid()
            session,row=await access(request,workspace_id)
            if not gemini_chat_enabled() or row['role']=='viewer':
                raise HTTPException(403,'Forbidden')
            await invoke(session,'POST','/v1/gemini/chats',{'operation':'objective_advance',
                'workspace_id':str(workspace_id),'root_id':str(run_id),'digest':values['digest'],'consent':True})
            return redirect(workspace_path(str(workspace_id),'gemini-chat/'+str(run_id)))
        decision=values.pop('decision',None) if operation in ('continue','edit','regenerate') else None
        if operation in ('continue','edit'):
            exact(values,'confirm','id','prompt','max_output')
        elif operation=='reroute':
            exact(values,'confirm','id','model_id','digest')
            if (not re.fullmatch(r'models/[a-zA-Z0-9._-]{1,193}',values['model_id'])
                    or not re.fullmatch('[0-9a-f]{64}',values['digest'])):
                invalid()
        elif operation=='regenerate':
            exact(values,'confirm','id')
        else:
            exact(values,'confirm')
        if values['confirm']!='yes':
            invalid()
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(run_id)
        if operation in ('regenerate','continue','edit','reroute'):
            if not gemini_chat_enabled():
                raise HTTPException(404,'Gemini chat disabled')
            if row['role']=='viewer':
                raise HTTPException(403,'Forbidden')
            next_id=uid(values['id'])
            payload={'operation':operation,'workspace_id':workspace,'id':next_id,'source_id':identifier,'consent':True}
            if operation in ('continue','edit'):
                payload.update(prompt=text(values['prompt'],2000 if operation=='continue' else 4000),
                               max_output=integer(values['max_output'],1,512))
            if operation=='reroute':
                payload.update(model_id=values['model_id'],digest=values['digest'])
            elif decision is None:
                del payload['consent']
                payload.update(operation='turn_preview',action=operation)
                view=record(await invoke(session,'POST','/v1/gemini/chats',payload))
                if (view.get('workspace_id'),view.get('actor_id'),view.get('source_id'),view.get('id'),view.get('action'))!=(
                        workspace,str(session.user_id),identifier,next_id,operation):
                    bad_core()
                fields=hidden('id',next_id)+hidden('decision',view['decision'])
                if operation!='regenerate':
                    fields+=hidden('prompt',payload['prompt'])+hidden('max_output',str(payload['max_output']))
                path=workspace_path(workspace,'gemini-chat/'+identifier)
                content=('<p>'+e(view['destination'])+' · up to '+e(str(view['max_output']))+' output tokens</p>'
                         +'<pre>'+e(view['prompt'])+'</pre><p>Connection '+e(view['binding'])+'</p>'
                         +action(request,path+'/'+operation,fields+confirm('Authorize this exact transfer to Gemini'),'Send reviewed request')
                         +link(path,'Discard preview'))
                return ui(request,'Review Gemini transfer',content,row=row)
            else:
                if not re.fullmatch('[a-f0-9]{64}',decision):
                    invalid()
                payload.update(operation='turn_submit',action=operation,decision=decision)
            result=check_gemini_run(await invoke(session,'POST','/v1/gemini/chats',payload),workspace,session,next_id)
            if operation=='reroute' and result['model_id']!=values['model_id']:
                bad_core()
            if operation=='edit' and result['prompt']!=payload['prompt']:
                bad_core()
            return redirect(workspace_path(workspace,'gemini-chat/'+next_id))
        await gemini_chat_read(session,workspace,identifier)
        result=record(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':operation,'workspace_id':workspace,'id':identifier}))
        if operation=='forget':
            if result.get('removed') is not True:
                raise HTTPException(409,'Run was not removed')
            return redirect(workspace_path(workspace,'gemini-chat'))
        if result.get('status') not in {'CANCEL_REQUESTED','CANCELLED','SUCCEEDED','FAILED','RECONCILIATION_REQUIRED'}:
            bad_core()
        return redirect(workspace_path(workspace,'gemini-chat/'+identifier))

    @app.get('/app/workspaces/{workspace_id}/gemini-compare')
    async def gemini_compare(request: Request, workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        history=rows(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'list','workspace_id':workspace},array=True),10)
        released=[]
        for raw in history:
            entry=check_gemini_run(raw,workspace,session)
            if entry['answer_state']=='available':
                released.append(entry)
        content='<p>Compare saved answers from independently verified Gemini runs. This uses no new inference. Only the configured Gemini connection is supported.</p>'
        if len(released)<2:
            content+='<p>At least two released answers are required.</p>'
        else:
            fields=''
            for index,name in enumerate(('first','second','third','fourth')[:len(released)]):
                label = name.capitalize() + ' answer' + (' (optional)' if index>=2 else '')
                fields+=f'<label>{label}<select name="{name}"'+(' required>' if index<2 else '><option value="">None</option>')
                for i,entry in enumerate(released):
                    fields+=f'<option value="{e(entry["id"])}"{" selected" if index<2 and i==index else ""}>{e(entry["prompt"][:100])} · {e(entry["model_id"])}</option>'
                fields+='</select></label>'
            content+=action(request,workspace_path(workspace,'gemini-compare'),fields,'Compare saved answers')
        return ui(request,'Gemini comparison',content+link(workspace_path(workspace,'gemini-chat'),'Back to Chat'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-compare')
    async def gemini_compare_read(request: Request, workspace_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini chat disabled')
        values=await read_form(request)
        names=('first','second','third','fourth')
        if not {'first','second'}<=values.keys() or values.keys()-set(names):
            invalid()
        identifiers=[uid(values[name]) for name in names if name in names[:2] or values.get(name)]
        if len(set(identifiers))!=len(identifiers):
            invalid()
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        result=rows(await invoke(session,'POST','/v1/gemini/chats',{'operation':'compare',
            'workspace_id':workspace,'ids':identifiers},array=True),len(identifiers))
        if len(result)!=len(identifiers):
            bad_core()
        content='<p>Comparing saved answers. No inference requested.</p>'
        content += '<details data-comparison-ratings><summary>Rate these answers</summary>'
        content += '<p>Your ratings stay in this view. Use 1 for poor and 5 for excellent. Verify claims before rating accuracy.</p>'
        for number,item in enumerate(result,1):
            content += '<fieldset><legend>Answer '+str(number)+' · '+e(item.get('model_id',''))+'</legend>'
            content += '<label><input type="checkbox" autocomplete="off">My preferred answer</label>'
            for name in ('Accuracy','Completeness','Clarity','Relevance','Instruction following'):
                content += '<label>'+name+'<select autocomplete="off"><option value="">Unrated</option>'
                content += ''.join(f'<option>{score}</option>' for score in range(1,6))+'</select></label>'
            content += '<output>0 of 5 rated</output></fieldset>'
        content += '<button type="button">Reset ratings</button></details>'
        for identifier,raw in zip(identifiers,result):
            entry=check_gemini_run(raw,workspace,session,identifier)
            if entry['answer_state']!='available':
                bad_core()
            content+='<section><h2>'+e(entry['model_id'])+'</h2><h3>Prompt</h3><pre>'+e(entry['prompt'])+'</pre><h3>Released answer</h3><pre>'+e(entry['answer'])+'</pre>'+released_metrics(entry)+'</section>'
        if any(result[0][key]!=item[key] for item in result[1:] for key in ('prompt','max_output')):
            content='<p role="status">Prompts or output limits differ. Account for this when comparing usage and timing.</p>'+content
        if durable_local_available() and row['role']!='viewer':
            if len(identifiers)<=3:
                content += action(request,workspace_path(workspace,'gemini-compare/preview'),
                    hidden('id',str(uuid4()))+hidden('sources',','.join(identifiers))+
                    area('Local objective (400 bytes)', 'objective', 400, 'Advisory review only. For each excerpt, cite its ID and assess accuracy, completeness, clarity, relevance and instruction following. Explain evidence and limitations. Mark unknowns, especially when the original question or necessary facts are missing. Do not infer a winner from incomplete evidence.'),
                    'Preview excerpts for advisory local review')
            else:
                content += '<p>Select up to three answers for local review.</p>'
        return ui(request,'Gemini comparison',content+link(workspace_path(workspace,'gemini-compare'),'Choose other answers'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-compare/preview')
    @app.post('/app/workspaces/{workspace_id}/gemini-compare/review')
    async def compare_local(request: Request,workspace_id: UUID):
        if not gemini_chat_enabled() or not durable_local_available():
            raise HTTPException(404,'Local review unavailable')
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        values=await read_form(request)
        final=request.url.path.endswith('/review')
        exact(values,'id','sources','objective',*(['confirm','digest'] if final else []))
        if final and (values['confirm']!='yes' or not re.fullmatch('[0-9a-f]{64}',values['digest'])):
            invalid()
        workspace,identifier,goal=str(workspace_id),uid(values['id']),text(values['objective'],400)
        ids=[uid(item) for item in values['sources'].split(',')]
        if not 2<=len(ids)<=3 or len(set(ids))!=len(ids) or identifier in ids:
            invalid()
        result=bound(await invoke(session,'POST','/v1/local/runs',{
            'operation':'released_evidence' if final else 'evidence_preview','id':identifier,
            'workspace_id':workspace,'sources':ids,'objective':goal,'consent':final,
            **({'digest':values['digest']} if final else {})}),workspace,identifier)
        prompt=result.get('prompt')
        if result.get('actor_id')!=str(session.user_id) or not isinstance(prompt,str) or len(prompt.encode())>2000:
            bad_core()
        try:
            evidence=record(decode_execution_json(prompt))
        except ValueError:
            bad_core()
        refs=rows(evidence.get('sources'),3)
        if (evidence.get('objective')!=goal or 'recovery_root' in evidence
                or [item.get('id') for item in refs]!=ids
                or any(not isinstance(item.get('excerpt'),str) or not item['excerpt'].strip() for item in refs)):
            bad_core()
        if final:
            if (result.get('kind'),result.get('mode'),result.get('max_output'),result.get('resource_id'))!=('local_chat','team',512,identifier):
                bad_core()
            return redirect(workspace_path(workspace,'local-runs/'+identifier))
        digest=result.get('digest')
        if not isinstance(digest,str) or not re.fullmatch('[0-9a-f]{64}',digest):
            bad_core()
        content='<p>Advisory only. Excerpts may be incomplete. The copy remains in local history after the original is removed. No new provider request.</p><pre>'+e(prompt)+'</pre>'
        content+=action(request,workspace_path(workspace,'gemini-compare/review'),
            hidden('id',identifier)+hidden('sources',','.join(ids))+hidden('objective',goal)+hidden('digest',digest)
            +confirm('Authorize this exact copy and a local team run'),'Queue local review')
        return ui(request,'Review exact excerpts',content,row=row)

    def check_agent_view(value, workspace, session, root_id):
        view=record(value)
        if (view.get('root_id')!=root_id or view.get('workspace_id')!=workspace
                or view.get('actor_id')!=str(session.user_id) or not isinstance(view.get('task'),str)
                or len(view['task'].encode())>1200 or view.get('next_stage') not in (None,'review','finalize')):
            bad_core()
        stages=rows(view.get('stages'),3)
        if [stage.get('role') for stage in stages]!=['draft','review','finalize']:
            bad_core()
        identifiers=[uid(stage.get('id'),upstream=True) for stage in stages]
        if identifiers[0]!=root_id or len(set(identifiers))!=3 or stages[0].get('run') is None:
            bad_core()
        for stage in stages:
            if stage.get('run') is not None:
                check_gemini_run(stage['run'],workspace,session,stage['id'])
        return view

    @app.get('/app/workspaces/{workspace_id}/gemini-agents')
    async def gemini_agents(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini agents disabled')
        path=workspace_path(workspace,'gemini-agents')
        records=rows(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'agent_list','workspace_id':workspace},array=True),10)
        content='<p>Simple objectives go directly to the authorized model. Explicit task lists can begin with a specialist assignment. Other complex objectives can start with a planning call. Review and authorize each additional request after zero-cost release.</p>'
        if row['role']!='viewer':
            content+=action(request,path,hidden('id',str(uuid4()))+importer(workspace_id,'task')+area('Objective','task',2400)
                +input_box('Final output tokens','max_output',256,kind='number',min_value=1,max_value=512)
                +'<fieldset><legend>Optional aggregate hosted ceilings</legend><label>Input tokens<input type="number" name="aggregate_input_limit" min="1" max="3999996" step="1"></label><label>Input plus output tokens<input type="number" name="aggregate_total_limit" min="2" max="4001280" step="1"></label><p>Leave blank for the model-derived ceiling. New objectives only, not long direct prompts or local recovery.</p></fieldset>'
                +confirm('Authorize the first Gemini request for this objective'),'Start objective')
        items=[]
        for raw in records:
            entry=check_gemini_run(raw,workspace,session)
            items.append(link(path+'/'+entry['id'],entry['id'][:8]+' · '+entry['state']))
        if gemini_context_enabled() and row['role']!='viewer':
            content+='<p>'+link(workspace_path(workspace,'gemini-context'),'Preview private context for an objective')+'</p>'
        content+='<p>'+link(workspace_path(workspace,'gemini-chat'),'Open saved objectives and chat history')+'</p>'
        return ui(request,'Gemini Agent Studio',content+'<h2>Existing staged plans</h2>'+listing(items),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-agents')
    async def gemini_agent_start(request: Request,workspace_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini agents disabled')
        values=await read_form(request,max_bytes=16384)
        caps = {key:integer(values[key],minimum,maximum) for key,minimum,maximum in (
            ('aggregate_input_limit',1,3999996),('aggregate_total_limit',2,4001280)) if values.get(key)}
        exact(values,'id','task','max_output','confirm',*(key for key in ('aggregate_input_limit','aggregate_total_limit') if key in values))
        if values['confirm']!='yes':
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        workspace,identifier=str(workspace_id),uid(values['id'])
        task=text(values['task'],2400)
        view=record(await invoke(session,'POST','/v1/gemini/chats',{'operation':'objective_start',
            'workspace_id':workspace,'id':identifier,'task':task,
            'max_output':integer(values['max_output'],1,512),'consent':True,**caps}))
        if (view.get('workspace_id'),view.get('actor_id'),view.get('root_id'),view.get('task')) != (
                workspace,str(session.user_id),identifier,task):
            bad_core()
        return redirect(workspace_path(workspace,'gemini-chat/'+identifier))

    @app.get('/app/workspaces/{workspace_id}/gemini-agents/{root_id}')
    async def gemini_agent_detail(request: Request,workspace_id: UUID,root_id: UUID):
        session,row=await access(request,workspace_id)
        workspace,identifier=str(workspace_id),str(root_id)
        view=check_agent_view(await invoke(session,'POST','/v1/gemini/chats',
            {'operation':'agent_read','workspace_id':workspace,'root_id':identifier}),workspace,session,identifier)
        path=workspace_path(workspace,'gemini-agents/'+identifier)
        content='<h2>Task</h2><pre>'+e(view['task'])+'</pre>'
        for stage in view['stages']:
            content+='<section><h2>'+e(stage['role'])+'</h2>'
            run=stage.get('run')
            if run is not None:
                content+='<p role="status">'+e(run['state'])+' · '+e(run['answer_state'])+'</p>'
                if run['answer_state']=='available':
                    content+='<pre>'+e(run['answer'])+'</pre>'
                content+='<p>'+link(workspace_path(workspace,'gemini-chat/'+stage['id']),'Open individual run and cancellation controls')+'</p>'
            else:
                content+='<p>No accessible stage result.</p>'
            content+='</section>'
        if view['next_stage'] and gemini_chat_enabled() and row['role']!='viewer':
            content+=action(request,path,hidden('stage',view['next_stage'])
                +confirm('Send task and bounded released-answer excerpts to Gemini and save them with the next request'),
                'Queue or recover '+view['next_stage'])
        return ui(request,'Gemini agent plan',content+'<p>'+link(path,'Refresh plan')+'</p>'+link(workspace_path(workspace,'gemini-agents'),'Back to plans'),row=row)

    @app.post('/app/workspaces/{workspace_id}/gemini-agents/{root_id}')
    async def gemini_agent_advance(request: Request,workspace_id: UUID,root_id: UUID):
        if not gemini_chat_enabled():
            raise HTTPException(404,'Gemini agents disabled')
        values=await read_form(request)
        exact(values,'confirm','stage')
        if values['confirm']!='yes':
            invalid()
        session,row=await access(request,workspace_id)
        if row['role']=='viewer':
            raise HTTPException(403,'Forbidden')
        workspace,identifier=str(workspace_id),str(root_id)
        view=await invoke(session,'POST','/v1/gemini/chats',{'operation':'agent_advance',
            'workspace_id':workspace,'root_id':identifier,'stage':choice(values['stage'],('review','finalize')),'consent':True})
        check_agent_view(view,workspace,session,identifier)
        return redirect(workspace_path(workspace,'gemini-agents/'+identifier))

    # The familiar top-level URLs resolve to an explicit workspace. Mutations
    # are always scoped by their path, never silently retargeted by another tab.
    @app.get('/app/{module}')
    async def module_entry(request: Request, module: str):
        if module not in FEATURES:
            raise HTTPException(404, "Page not found")
        session = await auth.current(request)
        memberships = await visible(session)
        if session.active_workspace not in memberships:
            await auth.select_workspace_async(session, next(iter(memberships), None))
        if session.active_workspace is None:
            return ui(request, FEATURES[module], '<p>No accessible workspace.</p>' + link('/app/workspaces', 'Manage workspaces'))
        destination = {'projects':'library/artifact/boards','library':'library/artifact'}.get(module,module)
        return redirect(workspace_path(session.active_workspace, 'tasks/'+module if module in task_titles else destination))


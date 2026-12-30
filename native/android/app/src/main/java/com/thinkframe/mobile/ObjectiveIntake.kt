package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

@Composable
internal fun SourceReferences(lines: JSONArray?) {
    if (lines == null || lines.length() == 0) return
    var expanded by remember(lines) { mutableStateOf(false) }
    TextButton(onClick = { expanded = !expanded }) {
        Text(if (expanded) "Hide source references" else "Source references")
    }
    if (expanded) {
        for (i in 0 until lines.length()) {
            SelectionContainer { Text(lines.getString(i)) }
        }
    }
}

private fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else (0 until length()).map { getJSONObject(it) }

private fun deliverableSummary(page: JSONObject, workspace: String, actor: String, id: String, version: Int): String {
    fun scoped(item: JSONObject) = item.get("workspace_id") == workspace &&
        item.get("actor_id") == actor && item.get("objective_id") == id
    require(scoped(page) && page.get("version") == version)
    val items = page.getJSONArray("items")
    require(items.length() <= 50)
    val lines = mutableListOf<String>()
    if (!page.isNull("run_summary")) {
        val summary = page.get("run_summary") as String
        require(summary.length in 1..128)
        lines.add(summary)
    }
    if (page.get("at_limit") as Boolean) lines.add("Only the latest 50 records were checked.")
    if (items.length() == 0) lines.add("No recent results to display.")
    for (item in items.objects()) {
        val status = item.get("status") as String
        require(scoped(item) && status in setOf("draft", "published"))
        val plan = UUID.fromString(item.getString("plan_id"))
        var line = (item.get("title") as String) + " · $status · plan $plan"
        if (item.has("objective_version")) {
            val revision = item.get("objective_version") as Int
            require(revision in 1..version)
            line += " · objective revision $revision"
        } else line += " · objective revision unconfirmed"
        if (listOf("steps_total", "steps_succeeded", "steps_failed", "steps_skipped",
                "required_total", "required_succeeded").any { item.has(it) }) {
            val total = item.get("steps_total") as Int
            val passed = item.get("steps_succeeded") as Int
            require(total in 1..50 && passed in 0..total)
            line += " · $passed of $total linked steps succeeded"
            if (item.has("required_total") || item.has("required_succeeded")) {
                val required = item.get("required_total") as Int
                val met = item.get("required_succeeded") as Int
                require(item.has("objective_version") && required in 1..total && met in 0..minOf(required, passed)
                    && required - met <= total - passed)
                line += " · $met of $required required steps succeeded"
            }
            if (item.has("steps_failed") || item.has("steps_skipped")) {
                val failed = item.get("steps_failed") as Int
                val skipped = item.get("steps_skipped") as Int
                require(failed in 0..total && skipped in 0..total && passed + failed + skipped == total)
                line += " · $failed failed · $skipped skipped"
            }
        }
        if (status == "published") {
            val receipt = item.getString("publication_receipt_digest")
            require(receipt.matches(Regex("[a-f0-9]{64}")))
            line += " · receipt $receipt"
        }
        lines.add(line)
    }
    return lines.joinToString("\n")
}

private fun label(value: String) = value.replace('_', ' ')

private data class ToolDecision(val label: String, val operation: String, val fields: JSONObject)

@Composable
private fun PrivateToolCopy(item: JSONObject, enabled: Boolean, decide: (ToolDecision) -> Unit) {
    if (!item.isNull("studio_notice")) Text(item.getString("studio_notice"))
    item.optJSONObject("studio_copy")?.let { copy ->
        Text(copy.getString("title") + " · " + copy.getInt("bytes") + " bytes")
        if (copy.getBoolean("saved")) {
            Text("Saved privately in Studio under Objectives.")
        } else {
            Button({
                decide(ToolDecision("Keep this private copy in Studio after the result expires", "save_tool_result",
                    JSONObject().put("artifact_id", item.getString("id")).put("digest", copy.getString("digest"))))
            }, enabled = enabled) { Text("Save private copy to Studio") }
        }
    }
}

@Composable
private fun ToolReviewControls(review: JSONObject?, version: Int, enabled: Boolean,
    send: (String, JSONObject) -> Unit, openDraft: (String) -> Unit) {
    var decision by remember(review, version) { mutableStateOf<ToolDecision?>(null) }
    Button({ send("review_tools", JSONObject().put("version", version)) }, enabled = enabled) {
        Text(if (review == null) "Review sandbox run" else "Refresh sandbox run")
    }
    if (review == null) return
    if (!review.isNull("receipt")) Text(review.getString("receipt"))
    Text(review.getString("summary"))
    if (!review.isNull("queue_notice")) Text(review.getString("queue_notice"))
    if (!review.isNull("dispatch_notice")) Text(review.getString("dispatch_notice"))
    review.optJSONObject("activity")?.let { activity ->
        var expanded by remember(review) { mutableStateOf(false) }
        Text(activity.getString("summary"))
        activity.optJSONArray("impact")?.takeIf { it.length() > 0 }?.let { impact ->
            Text("Dependency impact")
            for (i in 0 until impact.length()) Text(impact.getString(i))
        }
        TextButton({ expanded = !expanded }) { Text(if (expanded) "Hide activity" else "Assignments and resource use") }
        if (expanded) {
            Text("Plan " + activity.getString("plan"))
            Text(activity.getString("timing"))
            Text(activity.getString("usage"))
            activity.optJSONArray("performance")?.takeIf { it.length() > 0 }?.let { lines ->
                Text("Time and agent usage")
                for (i in 0 until lines.length()) Text(lines.getString(i))
            }
            val tasks = activity.getJSONArray("steps")
            for (i in 0 until tasks.length()) Text(tasks.getString(i))
            Text("Queue history")
            val history = activity.getJSONArray("events")
            for (i in 0 until history.length()) Text(history.getString(i))
        }
    }
    for (item in review.optJSONArray("results").objects()) {
        Text(item.getString("title") + " · " + item.getString("status"))
        SelectionContainer { Text(item.getString("answer")) }
        PrivateToolCopy(item, enabled) { decision = it }
        if (!item.isNull("receipt")) {
            SelectionContainer { Text("Publication receipt " + item.getString("receipt")) }
        } else if (item.getBoolean("publishable")) {
            Button({
                decision = ToolDecision("Publish this result in the workspace for revision $version", "publish_tool_result",
                    JSONObject().put("artifact_id", item.getString("id")).put("plan_id", item.getString("plan"))
                        .put("artifact_version", item.getInt("version")).put("digest", item.getString("digest")))
            }, enabled = enabled) { Text("Publish this result") }
        }
    }
    review.optJSONArray("timeline")?.let { events ->
        for (index in 0 until events.length()) Text(events.getString(index))
    }
    Text(review.getString("capacity"))
    if (!review.isNull("blocker")) Text(review.getString("blocker"))
    val permissionReview = review.optJSONArray("permission_review")
    if (permissionReview != null) {
        Text("Permissions by step")
        for (index in 0 until permissionReview.length()) Text(permissionReview.getString(index))
    } else {
        Text("Unavailable optional work and dependent steps may be skipped.")
    }
    val steps = review.getJSONArray("steps")
    for (index in 0 until steps.length()) SelectionContainer { Text(steps.getString(index)) }
    for (permission in review.getJSONArray("permissions").objects()) {
        Text(permission.getString("label"))
        permission.optString("impact").takeIf { it.isNotBlank() }?.let { Text(it) }
        val digest = permission.optString("digest")
        if (review.getBoolean("owner") && digest.isNotBlank()) {
            val active = permission.getBoolean("active")
            val tool = permission.getString("name")
            val action = (if (active) "Revoke " else "Allow for one hour · ") + tool + " across this workspace"
            Button({
                decision = ToolDecision(action, "tool_permission", JSONObject().put("capability", tool).put("enabled", !active).put("digest", digest))
            }, enabled = enabled) { Text(action) }
        }
    }
    review.optJSONObject("original")?.let { original ->
        val target = original.getString("id")
        SelectionContainer { Text("Original objective $target") }
        SelectionContainer { Text(original.getString("overview")) }
        Button({ openDraft(target) }, enabled = enabled) { Text("Open original objective") }
    }
    review.optJSONObject("remaining")?.let { offer ->
        if (offer.has("draft")) {
            val draft = offer.getString("draft")
            SelectionContainer { Text("Recovery draft $draft") }
            if (!offer.isNull("overview")) {
                SelectionContainer { Text(offer.getString("overview")) }
                offer.optJSONObject("report")?.let { report ->
                    PrivateToolCopy(report, enabled) { decision = it }
                }
            }
            Button({ openDraft(draft) }, enabled = enabled) { Text("Open recovery draft") }
        } else {
            Text("Unsent work · completed outputs stay on the original objective")
            if (!offer.isNull("notice")) Text(offer.getString("notice"))
            val steps = offer.getJSONArray("steps")
            for (i in 0 until steps.length()) Text(steps.getString(i))
            Button({
                decision = ToolDecision("Save these steps separately without running them", "save_remaining",
                    JSONObject().put("plan_id", offer.getString("plan")).put("digest", offer.getString("digest")))
            }, enabled = enabled) { Text("Save recovery draft") }
        }
    }
    if (review.has("digest")) Button({
        decision = ToolDecision("Authorize one run of these operations for revision $version", "queue_tools",
            JSONObject().put("digest", review.getString("digest")))
    }, enabled = enabled) { Text("Queue tool run") }
    if (review.has("request_id")) Button({
        val revision = review.getInt("request_version")
        decision = ToolDecision("Stop the tool run for revision $revision", "stop_tools",
            JSONObject().put("request_id", review.getString("request_id")).put("request_version", revision))
    }, enabled = enabled) { Text("Cancel tool run") }
    decision?.let { action ->
        AlertDialog(onDismissRequest = { decision = null }, title = { Text(action.label + "?") },
            confirmButton = { Button({
                decision = null
                send(action.operation, action.fields.put("version", version).put("confirmed", true))
            }, enabled = enabled) { Text("Confirm") } },
            dismissButton = { Button({ decision = null }) { Text("Back") } })
    }
}

@Composable
private fun LocalTextDraft(enabled: Boolean, save: (JSONObject) -> Unit) {
    var toolsExpanded by remember { mutableStateOf(false) }
    var task by remember { mutableStateOf("summary") }
    var original by remember { mutableStateOf("") }
    var revised by remember { mutableStateOf("") }
    Button({ toolsExpanded = !toolsExpanded }, enabled = enabled) { Text(if (toolsExpanded) "Hide text tools" else "Local text tools") }
    if (!toolsExpanded) return
    val diff = task in listOf("line_diff", "revision_report", "revision_report_sha256", "revision_report_optional_sha256")
    fun units(text: String) = text.codePointCount(0, text.length)
    val separator = "\n--- revised ---\n"
    val ambiguous = diff && (original + separator + revised).split(separator) != listOf(original, revised)
    val remaining = (if (diff) 495 - units(revised) else 512) - units(original)
    for ((key, label) in listOf("summary" to "Counts and SHA-256",
        "summary_optional_sha256" to "Counts with optional SHA-256", "text_stats" to "Counts",
        "sha256" to "SHA-256", "line_diff" to "Compare lines",
        "revision_report" to "Revision report (counts and line changes)",
        "revision_report_sha256" to "Revision report with SHA-256 for both versions",
        "revision_report_optional_sha256" to "Revision report with optional SHA-256")) {
        Button({ task = key }, enabled = enabled && key != task) { Text(if (key == task) "Selected · $label" else label) }
    }
    OutlinedTextField(original, {
        val value = it.replace("\r\n", "\n")
        if (units(value) <= 512) original = value
    }, enabled = enabled, label = { Text("Original text") })
    if (diff) OutlinedTextField(revised, {
        val value = it.replace("\r\n", "\n")
        if (units(value) <= 495) revised = value
    }, enabled = enabled, label = { Text("Revised text") })
    if (ambiguous) Text("Remove the reserved --- revised --- separator from the text before comparing.")
    Text("$remaining characters left. Line endings use LF. Saving does not run tools.")
    Button({
        val body = JSONObject().put("task", task).put("original", original)
        if (diff) body.put("revised", revised)
        save(body)
    }, enabled = enabled && !ambiguous && remaining >= 0 && original.isNotBlank() && (!diff || revised.isNotBlank())) {
        Text("Save local text task")
    }
}

@Composable
fun ObjectiveIntake(api: NativeApi, workspace: String) {
    val scope = rememberCoroutineScope()
    var expanded by remember(api, workspace) { mutableStateOf(false) }
    var instructions by remember(api, workspace) { mutableStateOf("") }
    var missing by remember(api, workspace) { mutableStateOf("") }
    var id by remember(api, workspace) { mutableStateOf("") }
    var intake by remember(api, workspace) { mutableStateOf<JSONObject?>(null) }
    var history by remember(api, workspace) { mutableStateOf<JSONObject?>(null) }
    val answers = remember(api, workspace) { mutableStateMapOf<String, String>() }
    var launch by remember(api, workspace) { mutableStateOf<JSONObject?>(null) }
    var executionChoice by remember(api, workspace) { mutableStateOf<JSONObject?>(null) }
    var pending by remember(api, workspace) { mutableStateOf(false) }
    var notice by remember(api, workspace) { mutableStateOf("") }
    var citations by remember(api, workspace) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var confirmation by remember(api, workspace) { mutableStateOf<Pair<String, JSONObject?>?>(null) }
    var recent by remember(api, workspace) { mutableStateOf(emptyList<Pair<String,String>>()) }
    val owner = remember(api, workspace) { Any() }
    val currentOwner by rememberUpdatedState(owner)

    fun send(operation: String, values: JSONObject = JSONObject()) {
        val target = runCatching { UUID.fromString(id).toString() }.getOrNull() ?: return
        if (pending || id.lowercase() != target) return
        citations = emptyList()
        pending = true
        notice = if (operation == "propose") "Assessing deliverables and routes…" else "Reading objective state…"
        scope.launch {
            try {
                val actor = api.approvalIdentity()
                suspend fun request(kind: String, body: JSONObject = JSONObject()): JSONObject {
                    body.put("id", target).put("operation", kind)
                    val launching = kind in setOf("launch", "launch_preview")
                    return JSONObject(api.templateCommand(workspace, actor, "objectives", body)).also {
                        require(it.getString("id") == target && it.getString("workspace_id") == workspace &&
                            it.getString("actor_id") == actor && (launching || !it.getBoolean("execution_authorized")))
                        if (launching) require(it.getString("proposal_id") == body.getString("proposal_id") &&
                            it.getString("digest") == body.getString("digest"))
                    }
                }
                var reviewConflict = false
                val result = try {
                    request(operation, values)
                } catch (conflict: APIConflictException) {
                    if (operation !in setOf("queue_tools", "tool_permission", "stop_tools", "save_remaining", "publish_tool_result", "save_tool_result") || currentOwner !== owner) throw conflict
                    currentCoroutineContext().ensureActive()
                    val version = values.getInt("version")
                    val updated = request("review_tools", JSONObject().put("version", version))
                    require(updated.getInt("version") == version && updated.optJSONObject("tool_review") != null &&
                        !updated.has("proposals"))
                    reviewConflict = true
                    updated
                }
                if (operation == "source_options") {
                    val current = requireNotNull(intake)
                    val version = current.getInt("version")
                    val choices = result.getJSONArray("reference_choices")
                    require(result.get("version") == version && choices.length() <= 6 &&
                        current.getString("actor_id") == actor && current.getString("id") == target)
                    val matches = List(choices.length()) { index ->
                        val choice = choices.getJSONObject(index)
                        val source = JSONObject(choice.getString("reference"))
                        val meta = source.getJSONObject("retrieval")
                        require(choice.getString("label").isNotBlank() && source.getString("kind") == "document" &&
                            meta.get("objective_id") == target && meta.get("intake_version") == version &&
                            meta.optString("receipt_id").isNotBlank())
                        choice
                    }
                    require(api.approvalIdentity() == actor)
                    currentCoroutineContext().ensureActive()
                    if (currentOwner !== owner || intake !== current || id.lowercase() != target) return@launch
                    citations = matches
                    notice = if (matches.isEmpty()) "No new matching citations." else "Attach a chunk to save a new revision for review."
                    return@launch
                }
                if (operation == "save_tool_result" && !reviewConflict) {
                    val review = result.getJSONObject("tool_review")
                    val targets = review.getJSONArray("results").objects() +
                        listOfNotNull(review.optJSONObject("remaining")?.optJSONObject("report"))
                    val saved = targets
                        .single { it.optJSONObject("studio_copy")?.opt("saved") == true }
                    require(saved.get("id") == values.get("artifact_id") &&
                        saved.getJSONObject("studio_copy").get("digest") == values.get("digest") &&
                        result.getInt("version") == values.getInt("version") && api.approvalIdentity() == actor)
                    currentCoroutineContext().ensureActive()
                    if (currentOwner !== owner) return@launch
                    intake = result
                    notice = ""
                    return@launch
                }
                if (operation == "save_answer" || operation == "save_referenced_answer") {
                    val key = if (operation == "save_answer") "studio_copy" else "reference_copy"
                    val copy = result.getJSONObject(key)
                    require(copy.get("saved") == true && copy.get("digest") == values.get("digest") &&
                        copy.get("id") == intake?.optJSONObject(key)?.opt("id") &&
                        result.getInt("version") == values.getInt("version") && api.approvalIdentity() == actor)
                    currentCoroutineContext().ensureActive()
                    if (currentOwner !== owner) return@launch
                    intake = result
                    notice = ""
                    return@launch
                }
                val proposed = if (result.has("proposals")) result else request("plans")
                val launching = operation in setOf("launch", "launch_preview")
                val reviewed = operation in setOf("clarify_candidate", "invalidate_candidate", "clarify_released", "choose_release_note")
                val retained = if (result.has("proposals") || launching || reviewed) request("read") else result
                require(api.approvalIdentity() == actor)
                currentCoroutineContext().ensureActive()
                if (currentOwner !== owner) return@launch
                intake = retained
                history = proposed
                launch = if (launching) result else null
                answers.clear()
                notice = if (reviewConflict) "Action unconfirmed. Check the refreshed run, permissions and saved results before taking another action." else ""
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                if (currentOwner === owner) {
                    if (operation == "source_options") {
                        notice = "Citation search unavailable. Check the current objective before trying again."
                        return@launch
                    }
                    intake = null
                    history = null
                    launch = null
                    answers.clear()
                    notice = "Objective state unconfirmed. Read the saved ID and history before another action."
                }
            } finally {
                if (currentOwner === owner) pending = false
            }
        }
    }

    Button({ expanded = !expanded }, enabled = !pending) {
        Text(if (expanded) "Hide objective planning" else "Plan an objective")
    }
    if (!expanded) return
    var hosted by remember { mutableStateOf(false) }
    Column {
        if (id.isBlank()) androidx.compose.runtime.key(owner) {
            LocalTextDraft(!pending) { fields ->
                id = UUID.randomUUID().toString()
                send("save_tool_draft", fields)
            }
        }
        Button({ hosted = !hosted }, enabled = !pending) { Text(if (hosted) "Consider Gemini for separate review" else "Local only · change") }
        OutlinedTextField(instructions, { if (it.length <= 2400) instructions = it },
            label = { Text("Objective instructions") }, enabled = !pending)
        OutlinedTextField(missing, { if (it.length <= 400) missing = it },
            label = { Text("Missing information to request, if known") }, enabled = !pending)
        Button({
            id = UUID.randomUUID().toString()
            val required = JSONArray()
            if (missing.isNotBlank()) required.put(JSONObject().put("id", "details").put("question", missing))
            send("submit", JSONObject().put("intake", JSONObject()
                .put("instructions", instructions).put("surface", "chat").put("privacy", if (hosted) "review_hosted" else "local_only").put("missing_inputs", required)))
        }, enabled = !pending && id.isBlank() && instructions.isNotBlank()) { Text("Save objective") }
        OutlinedTextField(id, {
            id = it.trim().take(36).lowercase()
            citations = emptyList()
            intake = null
            history = null
            launch = null
            answers.clear()
        }, label = { Text("Saved objective ID") }, enabled = !pending)
        fun browseRecent(before:String?=null){
            if(pending)return
            pending = true
            recent = emptyList()
            notice = "Reading retained objectives…"
            scope.launch {
                try {
                    val actor = api.approvalIdentity()
                    val correlation = UUID.randomUUID().toString()
                    val body = JSONObject().put("operation","recent").put("id",correlation)
                    if(before!=null)body.put("before",before)
                    val result = JSONObject(api.templateCommand(workspace,actor,"objectives",body))
                    require(result.get("actor_id")==actor && result.get("workspace_id")==workspace &&
                        result.get("id")==correlation && result.get("execution_authorized")==false)
                    val items = result.getJSONArray("items")
                    require(items.length() <= 32)
                    val choices = (0 until items.length()).map { index ->
                        val row = items.getJSONObject(index)
                        val key = row.getString("id")
                        require(UUID.fromString(key).toString()==key && row.getInt("version")>0)
                        val caption = (if(row.getBoolean("cancelled")) "Cancelled · " else "") +
                            row.getString("created_at") + " · Revision " + row.getInt("version")
                        key to caption
                    }
                    require(choices.distinctBy { it.first }.size==choices.size && api.approvalIdentity()==actor)
                    currentCoroutineContext().ensureActive()
                    if(currentOwner === owner){
                        recent = choices
                        notice = if(choices.isNotEmpty()) "" else if(before==null) "No retained objectives in this workspace." else "No older retained objectives."
                    }
                } catch(error:CancellationException){ throw error }
                catch(_:Exception){ if(currentOwner === owner) notice="Recent objectives unavailable." }
                finally { if(currentOwner === owner) pending=false }
            }
        }
        OutlinedButton({browseRecent()},enabled=!pending){ Text("Browse my retained objectives") }
        recent.forEach { (key,caption) ->
            OutlinedButton({
                citations=emptyList();intake=null;history=null;launch=null;answers.clear()
                recent=emptyList();id=key;send("read")
            },enabled=!pending){ Text("$caption · $key") }
        }
        if(recent.size==32){
            val before=recent.last().first
            OutlinedButton({browseRecent(before)},enabled=!pending){Text("Browse older objectives")}
        }
        Button({ send("read") }, enabled = !pending && id.length == 36) { Text("Read objective and history") }
        OutlinedButton({
            if (!pending) {
                pending = true
                notice = "Checking worker hosts…"
                scope.launch {
                    try {
                        val actor = api.approvalIdentity()
                        val snapshot = JSONObject(api.templateCommand(workspace, actor, "workerAvailability", JSONObject()))
                        val summary = snapshot.get("summary") as String
                        require(snapshot.get("workspace_id") == workspace && snapshot.get("actor_id") == actor &&
                            summary.length in 1..160 && api.approvalIdentity() == actor)
                        currentCoroutineContext().ensureActive()
                        if (currentOwner === owner) notice = summary
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Exception) {
                        if (currentOwner === owner) notice = "Worker status unavailable. Try again."
                    } finally {
                        if (currentOwner === owner) pending = false
                    }
                }
            }
        }, enabled = !pending) { Text("Check worker availability") }
        if (notice.isNotEmpty()) Text(notice)
        val retained = intake
        if (retained != null && retained.optString("id") == id) {
            val state = retained.getString("state")
            val version = retained.getInt("version")
            Text(label(state) + " · revision " + version)
            val target = retained.getString("id")
            val routeActor = retained.optString("actor_id")
            var token by remember(owner, target, version, routeActor) { mutableStateOf("") }
            var transition by remember(owner, target, version, routeActor) { mutableStateOf<Pair<String, String>?>(null) }
            var tracking by remember(owner, target, version, routeActor) { mutableStateOf<String?>(null) }
            var confirmingSwitch by remember(owner, target, version, routeActor) { mutableStateOf(false) }
            var confirming by remember(owner, target, version, routeActor) { mutableStateOf(false) }
            var runId by remember(owner, target, routeActor) { mutableStateOf("") }
            var runState by remember(owner, target, routeActor) { mutableStateOf("") }
            var answer by remember(owner, target, routeActor) { mutableStateOf("") }
            var runNotice by remember(owner, target, version, routeActor) { mutableStateOf("") }
            var routeNotice by remember(owner, target, version, routeActor) { mutableStateOf("") }
            LaunchedEffect(owner, target, version, routeActor, tracking) {
                val ticket = tracking ?: return@LaunchedEffect
                val deadline = android.os.SystemClock.elapsedRealtime() + 240_000L
                try {
                    while (android.os.SystemClock.elapsedRealtime() < deadline) {
                        kotlinx.coroutines.delay(2500L)
                        if (currentOwner !== owner || id != target || tracking != ticket) return@LaunchedEffect
                        val receipt = JSONObject(api.templateCommand(workspace, routeActor, "modelTransition",
                            JSONObject().put("objective_id", target).put("transition_id", ticket)))
                        require(api.approvalIdentity() == routeActor)
                        currentCoroutineContext().ensureActive()
                        if (currentOwner !== owner || id != target || tracking != ticket) return@LaunchedEffect
                        val phase = receipt.getString("state")
                        routeNotice = when (phase) {
                            "requested" -> "Waiting for the local supervisor…"
                            "draining" -> "Waiting for active requests to finish…"
                            "loading" -> "Loading the selected model…"
                            "ready" -> "Model ready. Check local model fit again before running."
                            "restored" -> "Switch failed. The previous model was restored."
                            "superseded" -> "The selection or objective changed. Check local model fit again."
                            "failed" -> "The switch failed. Check local model fit before retrying."
                            else -> error("Unknown transition state")
                        }
                        if (phase !in setOf("requested", "draining", "loading")) {
                            tracking = null
                            return@LaunchedEffect
                        }
                    }
                    if (currentOwner !== owner || id != target || tracking != ticket) return@LaunchedEffect
                    routeNotice = "Progress monitoring ended. The switch may still be running. Check local model fit before retrying."
                    tracking = null
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                    currentCoroutineContext().ensureActive()
                    if (currentOwner === owner && id == target && tracking == ticket) {
                        routeNotice = "Switch progress unavailable. Check local model fit before retrying."
                        tracking = null
                    }
                }
            }
            Button({
                if (pending || tracking != null) return@Button
                pending = true
                token = ""
                transition = null
                confirmingSwitch = false
                routeNotice = "Checking the local model…"
                scope.launch {
                    try {
                        val actor = retained.getString("actor_id")
                        val result = JSONObject(api.templateCommand(workspace, actor, "modelRoute",
                            JSONObject().put("objective_id", target)))
                        val engine = result.getString("engine")
                        val device = result.getString("device")
                        val input = result.get("input_tokens") as Int
                        val output = result.get("output_reserved") as Int
                        val limit = result.get("context_limit") as Int
                        require(engine in setOf("llama.cpp", "transformers") &&
                            device in setOf("cpu", "cuda") && result.get("capacity_reserved") == false &&
                            input > 0 && output > 0 && input.toLong() + output <= limit)
                        require(api.approvalIdentity() == actor)
                        currentCoroutineContext().ensureActive()
                        if (currentOwner === owner && id == target && intake === retained) {
                            val digest = result.optString("route_token")
                            if (result.opt("dispatch_allowed") == true && result.opt("objective_version") == version &&
                                digest.matches(Regex("[0-9a-fA-F]{64}"))) token = digest
                            val active = result.opt("active_model") as? String
                            val revision = result.opt("active_revision") as? String
                            val loaded = if (!active.isNullOrBlank() && !revision.isNullOrBlank())
                                "Loaded model · $active · $revision\n" else ""
                            val suggested = result.opt("suggested_model") as? String
                            val change = result.opt("transition_token") as? String
                            val needsPlan = result.opt("plan_required") == true
                            if ((token.isNotEmpty() || needsPlan) && result.opt("objective_version") == version &&
                                loaded.isNotEmpty() && !suggested.isNullOrBlank() &&
                                change != null && change.matches(Regex("[0-9a-f]{64}")))
                                transition = suggested to change
                            routeNotice = loaded + "$engine · ${device.uppercase()} · $input input + $output output tokens " +
                                "within a $limit token context. Preview only. No capacity reserved." +
                                if (needsPlan) " This estimate covers instructions only. Prepare a plan to include sources and dependencies." else ""
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Exception) {
                        if (currentOwner === owner && id == target && intake === retained)
                            routeNotice = "Local model fit unavailable. Check catalog access and listener availability."
                    } finally {
                        if (currentOwner === owner) pending = false
                    }
                }
            }, enabled = !pending && tracking == null) { Text("Check local model fit") }
            if (routeNotice.isNotEmpty()) Text(routeNotice)
            tracking?.let { ticket ->
                var confirmCancel by remember(owner, target, version, routeActor, ticket) { mutableStateOf(false) }
                OutlinedButton({ confirmCancel = true }, enabled = !pending) { Text("Cancel model switch") }
                if (confirmCancel) AlertDialog(
                    onDismissRequest = { confirmCancel = false },
                    title = { Text("Request cancellation of this switch?") },
                    text = { Text("Ask the supervisor to select the previous model again. A switch that has completed or is shared with another request cannot be cancelled here.") },
                    confirmButton = {
                        Button(onClick = {
                            confirmCancel = false
                            if (pending || currentOwner !== owner || intake !== retained || id != target ||
                                tracking != ticket) return@Button
                            pending = true
                            tracking = null
                            routeNotice = "Requesting switch cancellation…"
                            scope.launch {
                                try {
                                    val receipt = JSONObject(api.templateCommand(workspace, routeActor, "modelTransition",
                                        JSONObject().put("objective_id", target).put("transition_id", ticket).put("cancel", true)))
                                    require(api.approvalIdentity() == routeActor)
                                    currentCoroutineContext().ensureActive()
                                    if (currentOwner === owner && intake === retained && id == target) {
                                        routeNotice = when (receipt.opt("state")) {
                                            "cancellation_requested" -> "Cancellation requested. Check local model fit to confirm which model is loaded."
                                            "superseded" -> "The selection or objective changed. Check local model fit again."
                                            else -> error("Unexpected switch cancellation response")
                                        }
                                    }
                                } catch (error: CancellationException) {
                                    throw error
                                } catch (_: Exception) {
                                    currentCoroutineContext().ensureActive()
                                    if (currentOwner === owner && intake === retained && id == target)
                                        routeNotice = "Cancellation unconfirmed. The switch may still be running. Check local model fit before retrying."
                                } finally {
                                    if (currentOwner === owner) pending = false
                                }
                            }
                        }, enabled = !pending) { Text("Request cancellation") }
                    },
                    dismissButton = { TextButton({ confirmCancel = false }) { Text("Keep switching") } }
                )
            }
            val terminal = runState in setOf("succeeded", "completed", "failed", "cancelled", "canceled", "expired")
            fun modelCommand(operation: String) {
                if (pending || currentOwner !== owner || intake !== retained || id != target) return
                val dispatch = operation == "dispatch"
                val prepare = operation == "prepare"
                val reviewedToken = if (prepare) (transition?.second ?: return) else token
                val previous = runId
                if ((dispatch || prepare) && (tracking != null || reviewedToken.isEmpty() || (previous.isNotEmpty() && !terminal))) return
                val body = if (dispatch || prepare) JSONObject().put("objective_id", target)
                    .put("objective_version", version).put("route_token", reviewedToken).put("confirmed", true)
                else JSONObject().put("operation", operation).put("id", previous)
                if (dispatch || prepare) {
                    token = ""
                    transition = null
                    if (prepare) routeNotice = ""
                }
                pending = true
                runNotice = "Contacting local execution service…"
                scope.launch {
                    try {
                        if (prepare) {
                            val receipt = JSONObject(api.templateCommand(workspace, routeActor, "modelPrepare", body))
                            val ticket = receipt.getString("transition_id")
                            require(receipt.opt("state") == "requested" && ticket.matches(Regex("[0-9a-f]{64}")) &&
                                api.approvalIdentity() == routeActor)
                            currentCoroutineContext().ensureActive()
                            if (currentOwner === owner && intake === retained && id == target) {
                                tracking = ticket
                                runNotice = ""
                                routeNotice = "Switch requested. Waiting for the local listener…"
                            }
                            return@launch
                        }
                        if (operation == "deliverables") {
                            val page = JSONObject(api.templateCommand(workspace, routeActor, "deliverables",
                                JSONObject().put("objective_id", target).put("version", version)))
                            val summary = deliverableSummary(page, workspace, routeActor, target, version)
                            require(api.approvalIdentity() == routeActor)
                            currentCoroutineContext().ensureActive()
                            if (currentOwner === owner && intake === retained && id == target) runNotice = summary
                            return@launch
                        }
                        if (operation == "history") {
                            val history = JSONObject(api.templateCommand(workspace, routeActor, "modelHistory",
                                JSONObject().put("id", previous)))
                            require(history.get("run_id") == previous)
                            val bound = history.get("context_bound") as Boolean
                            val rows = history.getJSONArray("attempts")
                            require(rows.length() <= 3)
                            var limit = 4
                            val attempts = (0 until rows.length()).joinToString("\n") { index ->
                                val row = rows.getJSONObject(index)
                                val attempt = row.get("attempt") as Int
                                require(attempt in 1 until limit)
                                limit = attempt
                                val published = row.get("published")
                                require(published == JSONObject.NULL || (published is String && published.isNotBlank()))
                                val expired = row.get("expired") as Boolean
                                val state = when {
                                    published != JSONObject.NULL -> "selection published"
                                    expired -> "lease expired without confirmation"
                                    else -> "awaiting publication"
                                }
                                "Attempt $attempt · $state"
                            }
                            require(api.approvalIdentity() == routeActor)
                            currentCoroutineContext().ensureActive()
                            if (currentOwner === owner && intake === retained && id == target && runId == previous) {
                                runNotice = attempts.ifEmpty { "No worker switch recorded." } + "\n" +
                                    (if (bound) "Listener profile bound." else "No listener profile bound.")
                            }
                            return@launch
                        }
                        if (operation == "releases") {
                            val rows = JSONArray(api.templateCommand(workspace, routeActor, "modelReleases",
                                JSONObject().put("id", previous)))
                            require(rows.length() <= 32)
                            val details = (0 until rows.length()).joinToString("\n") { index ->
                                val row = rows.getJSONObject(index)
                                val device = row.getString("device")
                                val attempt = row.get("attempt") as Int
                                require(row.get("objective_version") == version && row.getString("job_id") == previous && row.getString("objective_id") == target &&
                                    row.get("reservation_released") == true && device in setOf("cpu", "cuda") && attempt in 1..5)
                                val released = row.get("released_at") as String
                                val reason = label(row.get("release_reason") as String)
                                "Attempt $attempt · ${device.uppercase()} reservation released $released · $reason"
                            }
                            require(api.approvalIdentity() == routeActor)
                            currentCoroutineContext().ensureActive()
                            if (currentOwner === owner && intake === retained && id == target && runId == previous)
                                runNotice = if (details.isEmpty()) "No release recorded yet."
                                    else "$details\nPhysical memory reclamation is unverified."
                            return@launch
                        }
                        if (operation == "cancel") {
                            api.templateCommand(workspace, routeActor, "agent", body)
                            body.put("operation", "read")
                        }
                        val row = JSONObject(api.templateCommand(workspace, routeActor,
                            if (dispatch) "modelDispatch" else "agent", body))
                        val key = row.getString("id")
                        require(UUID.fromString(key).toString() == key && (dispatch || key == previous))
                        val status = row.getString("state")
                        require(api.approvalIdentity() == routeActor)
                        currentCoroutineContext().ensureActive()
                        if (currentOwner === owner && intake === retained && id == target) {
                            runId = key
                            runState = status
                            answer = (row.optJSONObject("result")?.opt("text") as? String).orEmpty()
                            runNotice = if (row.optBoolean("cancel_requested") && status == "running") "Cancellation requested." else ""
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Exception) {
                        if (currentOwner === owner && intake === retained && id == target)
                            runNotice = if (dispatch) "Submission unconfirmed. Check local runs before retrying."
                                else if (prepare) "Switch unconfirmed. Check local model fit before retrying."
                                else if (operation == "deliverables") "Results unavailable. Refresh the saved objective."
                                else if (operation == "history") "Model handoff history unavailable."
                                else if (operation == "releases") "Release evidence unavailable. Try again."
                                else "Run update unavailable. Refresh to check its state."
                    } finally {
                        if (currentOwner === owner) pending = false
                    }
                }
            }
            if (tracking == null && (runId.isEmpty() || terminal)) {
                transition?.let { (model, _) ->
                    OutlinedButton({ confirmingSwitch = true }, enabled = !pending) { Text("Load recommended model · $model") }
                    if (confirmingSwitch) AlertDialog(
                        onDismissRequest = { confirmingSwitch = false },
                        title = { Text("Switch the shared model?") },
                        text = { Text("Load $model for revision $version. Queued jobs pinned to the previous model may be interrupted. You’ll need to confirm execution separately.") },
                        confirmButton = { Button({
                            confirmingSwitch = false
                            modelCommand("prepare")
                        }, enabled = !pending) { Text("Switch model") } },
                        dismissButton = { TextButton({ confirmingSwitch = false }) { Text("Keep current model") } }
                    )
                }
            }
            if (tracking == null && token.isNotEmpty() && (runId.isEmpty() || terminal)) {
                Button({ confirming = true }, enabled = !pending) { Text("Run with local model") }
                if (confirming) AlertDialog(
                    onDismissRequest = { confirming = false },
                    title = { Text("Start local execution?") },
                    text = { Text("Send objective revision $version to the previewed local model and save its result.") },
                    confirmButton = { Button({ confirming = false; modelCommand("dispatch") }, enabled = !pending) { Text("Start run") } },
                    dismissButton = { Button({ confirming = false }) { Text("Back") } }
                )
            }
            if (state in setOf("ready_for_planning", "clarification_required")) {
                Button({ modelCommand("deliverables") }, enabled = !pending) { Text("Review recent results across plans") }
            }
            if (runNotice.isNotEmpty()) SelectionContainer { Text(runNotice) }
            if (runId.isNotEmpty()) {
                SelectionContainer { Text("Local run $runId · " + label(runState)) }
                Button({ modelCommand("history") }, enabled = !pending) { Text("Check model handoff") }
                Button({ modelCommand("read") }, enabled = !pending) { Text("Refresh local result") }
                if (!terminal) Button({ modelCommand("cancel") }, enabled = !pending) { Text("Cancel local run") }
                if (terminal || runState == "reconciliation_required")
                    Button({ modelCommand("releases") }, enabled = !pending) { Text("Check resource release") }
                if (answer.isNotBlank()) SelectionContainer { Text(answer) }
            }
            if (retained.has("release_notice")) Text(retained.getString("release_notice"))
            val notes = retained.optJSONArray("release_notes").objects()
            if (notes.isNotEmpty()) Text("Save a note for review. You can attach it to an eligible local task before approving the exact prompt. Neither action starts work.")
            for (note in notes) {
                val key = note.getString("key")
                val outcome = note.getString("outcome")
                val saved = note.getString("answer")
                if (saved.isNotEmpty()) {
                    Text("$outcome · $saved")
                    val attached = note.optBoolean("selected")
                    if (attached) Text("Attached to the local prompt for " + note.getString("anchor") + ".")
                    if (note.optBoolean("editable")) Button({
                        send("choose_release_note", JSONObject().put("version", version)
                            .put("request_id", UUID.randomUUID().toString()).put("anchor", note.getString("anchor"))
                            .put("released_digest", note.getString("digest")).put("replay_id", note.getString("replay_id"))
                            .put("choice_version", note.getInt("choice_version")).put("selected", !attached)
                            .put("confirmed", true))
                    }, enabled = !pending) { Text(if (attached) "Remove from local prompt" else "Attach to local prompt") }
                } else {
                    val draft = answers[key].orEmpty()
                    OutlinedTextField(draft, { if (it.toByteArray().size <= 400) answers[key] = it },
                        label = { Text("$outcome · 400 UTF-8 bytes maximum") }, enabled = !pending)
                    Button({
                        send("clarify_released", JSONObject().put("version", version).put("request_id", UUID.randomUUID().toString())
                            .put("anchor", note.getString("anchor")).put("released_digest", note.getString("digest"))
                            .put("answers", JSONObject().put(key, draft)))
                    }, enabled = !pending && draft.isNotBlank()) { Text("Save review note") }
                }
            }
            val execution = retained.optJSONObject("execution")
            if (execution != null) Text("Objective job " + execution.getString("id") + " · " + label(execution.getString("state")) +
                if (execution.optBoolean("cancellation_requested")) " · cancellation requested" else "")
            if (execution?.optString("state") == "succeeded") {
                if (retained.has("synthesis_notice")) {
                    Text(retained.getString("synthesis_notice"))
                    if (retained.has("synthesis_output")) {
                        SelectionContainer { Text(retained.getString("synthesis_output")) }
                        SourceReferences(retained.optJSONArray("citation_review"))
                    }
                }
                val output = retained.optString("sandbox_output")
                if (output.isNotBlank()) {
                    Text("Sandbox result")
                    SelectionContainer { Text(output) }
                } else if (retained.has("sandbox_notice")) Text(retained.getString("sandbox_notice"))
                if (retained.has("studio_notice")) Text(retained.getString("studio_notice"))
                if (retained.has("reference_copy_notice")) Text(retained.getString("reference_copy_notice"))
                for (key in listOf("studio_copy", "reference_copy")) {
                    val copy = retained.optJSONObject(key) ?: continue
                    val referenced = key == "reference_copy"
                    Text(copy.getString("title") + " · " + copy.getInt("bytes") + " bytes")
                    if (copy.getBoolean("saved")) {
                        Text("Saved privately in Studio under Objectives.")
                    } else {
                        Text("The private copy stays in Studio after this result expires.")
                        Button({
                            send(if (referenced) "save_referenced_answer" else "save_answer",
                                JSONObject().put("version", version).put("actor_id", routeActor)
                                .put("digest", copy.getString("digest")).put("confirmed", true))
                        }, enabled = !pending) {
                            Text(if (referenced) "Save private copy with source references" else "Save private copy to Studio")
                        }
                    }
                }
            }
            if (execution?.has("graph_revision") == true)
                Text("Graph revision " + execution.getInt("graph_revision") + " · active jobs " + execution.getInt("graph_active") +
                    if (execution.getBoolean("graph_open")) " · open" else " · closed")
            if (retained.has("answer_history_notice")) Text(retained.getString("answer_history_notice"))
            retained.optJSONArray("answer_history")?.let { history ->
                var showAnswers by remember(owner, target, version, routeActor) { mutableStateOf(false) }
                TextButton(onClick = { showAnswers = !showAnswers }) {
                    Text(if (showAnswers) "Hide clarification answers" else "Saved clarification answers")
                }
                if (showAnswers) for (item in history.objects()) {
                    val status = if (item.get("active") == true) "In use" else "Earlier answer"
                    Text("Revision " + item.getInt("version") + " · " + status)
                    Text(item.getString("question"))
                    SelectionContainer { Text(item.getString("answer")) }
                }
            }
            for (prior in retained.optJSONArray("intake_history").objects())
                Text("Earlier revision " + prior.getInt("previous_version") + " · " +
                    (prior.optJSONObject("intake")?.optString("instructions") ?: "Unavailable"))
            val contract = retained.optJSONObject("intake")
            var revision by remember(id, version) { mutableStateOf(contract?.toString(2).orEmpty()) }
            if (contract != null && state in setOf("ready_for_planning", "clarification_required")) {
                val review = retained.optJSONObject("tool_review")
                if (review != null && review.optBoolean("live") && review.has("run_id")) {
                    val run = review.getString("run_id")
                    var paused by remember(owner, target, version, run) { mutableStateOf(false) }
                    var stale by remember(owner, target, version, run) { mutableStateOf(false) }
                    Button({ paused = !paused; stale = false }, enabled = !pending) {
                        Text(if (paused) "Resume sandbox updates" else "Pause sandbox updates")
                    }
                    if (stale) Text("Last known state shown. Resume to reconnect.")
                    LaunchedEffect(owner, target, version, run, paused, pending, retained) {
                        if (paused || pending) return@LaunchedEffect
                        try {
                            kotlinx.coroutines.delay(5000)
                            val body = JSONObject().put("operation", "review_tools").put("id", target).put("version", version)
                            val next = JSONObject(api.templateCommand(workspace, routeActor, "objectives", body))
                            val updated = next.getJSONObject("tool_review")
                            require(next.getString("id") == target && next.getInt("version") == version &&
                                next.getString("workspace_id") == workspace && next.getString("actor_id") == routeActor &&
                                api.approvalIdentity() == routeActor && !next.getBoolean("execution_authorized") &&
                                updated.getString("run_id") == run && updated.get("live") is Boolean)
                            currentCoroutineContext().ensureActive()
                            if (currentOwner === owner && intake === retained && !pending && id == target)
                                intake = JSONObject(retained.toString()).put("tool_review", updated)
                        } catch (error: CancellationException) {
                            throw error
                        } catch (_: Exception) {
                            if (currentOwner === owner && intake === retained) { paused = true; stale = true }
                        }
                    }
                }
                ToolReviewControls(review, version,
                    !pending && revision == contract.toString(2) && answers.values.none { it.isNotEmpty() }, ::send) { draftId ->
                    id = draftId
                    intake = null
                    history = null
                    launch = null
                    answers.clear()
                    send("read")
                }
            }
            if (contract != null && state in setOf("ready_for_planning", "clarification_required")) {
                retained.optJSONObject("evidence_review")?.let { review ->
                    val sources = review.getJSONArray("sources").objects()
                    val targets = review.getJSONArray("targets").objects()
                    val original = sources.map { it.getString("selected") }
                    var selected by remember(owner, target, version, routeActor) { mutableStateOf(original) }
                    Text("Assign each original source to a required local output. Other steps can use released results. Saving creates a revision without running it. Review any prior clarification answers again.")
                    sources.forEachIndexed { index, item ->
                        Text(item.getString("label"))
                        targets.forEach { output ->
                            val key = output.getString("id")
                            OutlinedButton({
                                selected = selected.toMutableList().apply { this[index] = key }
                            }, enabled = !pending && selected[index] != key) {
                                Text((if (selected[index] == key) "Selected · " else "") + output.getString("label"))
                            }
                        }
                    }
                    Button({
                        send("revise", JSONObject().put("version", version).put("request_id", UUID.randomUUID().toString())
                            .put("intake", contract).put("source_assignments", JSONArray(selected)))
                    }, enabled = !pending && selected != original && selected.none { it.isBlank() }) {
                        Text("Save evidence assignments")
                    }
                }
                if (retained.has("shortlist_notice")) Text(retained.getString("shortlist_notice"))
                val shortlist = retained.optJSONArray("shortlist_options").objects()
                if (shortlist.isNotEmpty()) Text("Shortlists apply to this version. Attaching creates a revision and requires fresh clarification answers.")
                for (item in shortlist) {
                    OutlinedButton({
                        val fields = JSONObject().put("version", version).put("request_id", UUID.randomUUID().toString())
                            .put("candidate_turn_id", item.getString("turn")).put("anchor_turn_id", item.getString("anchor"))
                        if (item.has("selection")) send("invalidate_candidate", fields
                            .put("candidate_id", item.getString("selection")).put("reason", "Removed from shortlist"))
                        else send("clarify_candidate", fields.put("candidate_text_digest", item.getString("digest"))
                            .put("selection_reason", "Shortlisted for review"))
                    }, enabled = !pending && answers.values.none { it.isNotEmpty() }) { Text(item.getString("label")) }
                }
                retained.optJSONObject("summary_revision")?.let { summary ->
                    Text("Reduce oversized model inputs")
                    Text(summary.getString("description"))
                    Button({
                        send("revise", JSONObject().put("version", version).put("request_id", UUID.randomUUID().toString())
                            .put("intake", JSONObject(summary.getString("contract"))))
                    }, enabled = !pending && revision == contract.toString(2) && answers.values.none { it.isNotEmpty() }) {
                        Text("Save revised draft for review")
                    }
                }
                if (retained.has("shortlist_revision")) {
                    Button({
                        send("revise", JSONObject().put("version", version).put("request_id", UUID.randomUUID().toString())
                            .put("intake", JSONObject(retained.getString("shortlist_revision"))))
                    }, enabled = !pending && answers.values.none { it.isNotEmpty() }) {
                        Text("Attach shortlisted answers as a new revision")
                    }
                }
                if (retained.has("reference_notice")) Text(retained.getString("reference_notice"))
                var query by remember(owner, target, version, routeActor) { mutableStateOf("") }
                var collection by remember(owner, target, version, routeActor) { mutableStateOf("") }
                var method by remember(owner, target, version, routeActor) { mutableStateOf("text") }
                val canAttach = !pending && revision == contract.toString(2) && answers.values.none { it.isNotEmpty() }
                OutlinedTextField(query, { query = it.take(256); citations = emptyList() },
                    enabled = !pending, label = { Text("Find document evidence") })
                OutlinedTextField(collection, { collection = it.take(80); citations = emptyList() },
                    enabled = !pending, label = { Text("Collection (optional)") })
                Text("Search method · $method")
                for (mode in listOf("text", "vector", "hybrid")) {
                    Button({ method = mode; citations = emptyList() }, enabled = !pending && method != mode) { Text(mode) }
                }
                Button({
                    val discovery = JSONObject().put("method", method).put("query", query.trim())
                        .put("version", version).put("confirmed", true)
                    if (collection.isNotBlank()) discovery.put("collection", collection.trim())
                    send("source_options", JSONObject().put("discovery", discovery))
                }, enabled = canAttach && query.isNotBlank()) {
                    Text(if (method == "text") "Find exact citations" else "Embed query locally and find citations")
                }
                for (choice in citations + retained.optJSONArray("reference_choices").objects()) {
                    Button({
                        val draft = JSONObject(contract.toString())
                        val sources = draft.optJSONArray("sources") ?: JSONArray()
                        draft.put("sources", sources.put(JSONObject(choice.getString("reference"))))
                        send("revise", JSONObject().put("version", version)
                            .put("request_id", UUID.randomUUID().toString()).put("intake", draft))
                    }, enabled = canAttach) { Text(choice.getString("label")) }
                }
                if (state == "ready_for_planning" && retained.optBoolean("can_interpret") &&
                    retained.optBoolean("can_continue_interpretation")) {
                    Button({
                        val draft = JSONObject(contract.toString()).put("interpretation_only", true)
                            .put("continue_after_interpretation", true)
                        send("revise", JSONObject().put("version", version)
                            .put("request_id", UUID.randomUUID().toString()).put("intake", draft))
                    }, enabled = !pending) { Text("Prepare interpretation and reviewed follow-up") }
                }
                OutlinedTextField(revision, { revision = it }, enabled = !pending,
                    label = { Text("Edit objective contract and sources") })
                Button({
                    val updated = runCatching { JSONObject(revision) }.getOrNull()
                    if (updated == null) notice = "Invalid objective JSON"
                    else send("revise", JSONObject().put("version", version)
                        .put("request_id", UUID.randomUUID().toString()).put("intake", updated))
                }, enabled = !pending && revision != contract.toString(2)) { Text("Save new revision for review") }
            }
            contract?.optString("instructions")?.let { SelectionContainer { Text(it) } }
            for (item in contract?.optJSONArray("missing_inputs").objects()) {
                val question = item.getString("question")
                val key = item.getString("id")
                val previous = retained.optJSONObject("answers")?.optString(key).orEmpty()
                if (previous.isNotEmpty()) Text("$question · $previous")
                else if (key in setOf("source_evidence", "objective_conflict")) Text(question)
                else if (state == "clarification_required") {
                    OutlinedTextField(answers[key].orEmpty(), { if (it.length <= 400) answers[key] = it },
                        label = { Text(question) }, enabled = !pending)
                    retained.optJSONObject("previous_answers")?.optJSONObject(key)?.let { prior ->
                        OutlinedButton({ answers[key] = prior.getString("answer") },
                            enabled = !pending && answers[key].isNullOrEmpty()) {
                            Text("Review answer from version " + prior.getInt("version"))
                        }
                    }
                    Button({
                        send("clarify", JSONObject().put("request_id", UUID.randomUUID().toString())
                            .put("version", version).put("answers", JSONObject().put(key, answers[key])))
                    }, enabled = !pending && !answers[key].isNullOrBlank()) { Text("Save clarification") }
                }
            }
            if (state == "ready_for_planning")
                Button({ send("propose", JSONObject().put("version", version)
                    .put("proposal_id", UUID.randomUUID().toString())) }, enabled = !pending) { Text("Propose plan") }
            if (state in setOf("ready_for_planning", "clarification_required") ||
                (state == "admitted" && (execution?.optBoolean("graph_open") == true || execution?.optString("state") in setOf("queued", "running"))))
                Button({ confirmation = "cancel" to null }, enabled = !pending) { Text("Cancel objective") }

            for (evaluation in history?.optJSONArray("evaluations").objects()) {
                if (evaluation.getString("state") == "completed") continue
                Text("Planning evaluation · " + label(evaluation.getString("state")))
                if (evaluation.getBoolean("retryable") && evaluation.getInt("intake_version") == version && state == "ready_for_planning") Button({
                    send("propose", JSONObject().put("version", evaluation.getInt("intake_version"))
                        .put("proposal_id", evaluation.getString("proposal_id")))
                }, enabled = !pending) { Text("Resume planning evaluation") }
            }
            for (proposal in history?.optJSONArray("proposals").objects()) {
                Text("Plan " + proposal.getInt("revision") + " · " + label(proposal.getString("state")))
                val plan = proposal.optJSONObject("plan")
                if (plan != null) {
                    Text(label(plan.getString("strategy")))
                    if (proposal.optString("state") == "accepted" && proposal.optInt("intake_version") == version) {
                        proposal.optString("evidence_summary").takeIf { it.isNotBlank() }?.let { Text(it) }
                    }
                    proposal.optJSONArray("review_notes")?.let { notes ->
                        for (index in 0 until notes.length()) Text(notes.getString(index))
                    }
                    plan.optJSONObject("route_graph")?.let { SelectionContainer { Text(it.toString(2)) } }
                    for (requirement in plan.optJSONArray("requirements").objects())
                        Text(requirement.getString("outcome") + " · " + requirement.getString("completion"))
                    for (task in plan.optJSONArray("tasks").objects())
                        Text(task.getString("id") + " · deliverables " + task.getJSONArray("deliverables") +
                            " · dependencies " + task.getJSONArray("after"))
                    for (route in plan.optJSONArray("routes").objects())
                        Text(route.getString("model") + " · " + route.getString("reason") + " · measured input " +
                            route.optString("input_tokens", "unavailable") + " · output ceiling " + route.getInt("output_ceiling"))
                    val capabilities = plan.optJSONObject("capabilities")
                    if (capabilities != null) Text("Local text " + label(capabilities.getString("local_text")) +
                        " · Gemini " + label(capabilities.getString("gemini")))
                    val blockers = plan.getJSONArray("blockers")
                    for (index in 0 until blockers.length()) Text(label(blockers.getString(index)))
                }
                val currentPlan = proposal.getInt("intake_version") == version && state == "ready_for_planning"
                val eligible = plan?.optJSONArray("blockers")?.length() == 0
                if (currentPlan && eligible && proposal.getString("state") == "accepted")
                    Button({
                        send("launch_preview", JSONObject().put("proposal_id", proposal.getString("id"))
                            .put("digest", proposal.getString("digest"))
                            .put("seconds", when {
                                plan.optJSONObject("deterministic") != null -> 300
                                plan.getString("strategy") == "direct" -> 60
                                else -> 180
                            }))
                    }, enabled = !pending) { Text("Review exact execution") }
                val reviewed = launch
                if (reviewed != null && reviewed.optString("proposal_id") == proposal.getString("id") &&
                    reviewed.optString("digest") == proposal.getString("digest") &&
                    proposal.getInt("intake_version") == version && proposal.getString("state") == "accepted" &&
                    (reviewed.optJSONObject("job") != null || (currentPlan && eligible))) {
                    val job = reviewed.optJSONObject("job")
                    if (job != null) Text("Objective job " + job.getString("id") + " · " + label(job.getString("state")))
                    else {
                        SelectionContainer { Text(reviewed.optString("prompt")) }
                        val routes = reviewed.optJSONArray("routes").objects()
                        if (routes.isEmpty()) Text("No reviewed route is currently available.")
                        for (route in routes) {
                            Text(route.getString("model") + " · " + route.getString("processor") + " · " +
                                route.getInt("input_tokens") + if (route.has("transfer")) " input token upper bound" else " measured input tokens")
                            var consent by remember(route.getString("decision")) { mutableStateOf(false) }
                            if (route.has("transfer")) {
                                SelectionContainer { Text(route.getString("transfer")) }
                                Button({ consent = !consent }) { Text(if (consent) "Revoke transfer consent" else "Consent to this Gemini transfer") }
                            }
                            Button({
                                executionChoice = JSONObject().put("proposal_id", proposal.getString("id"))
                                    .put("digest", proposal.getString("digest")).put("decision", route.getString("decision"))
                                    .put("transfer_confirmed", consent).put("seconds", reviewed.getInt("seconds")).put("confirmed", true)
                                confirmation = "launch" to proposal
                            }, enabled = !pending && (!route.has("transfer") || consent)) { Text("Authorize execution") }
                        }
                    }
                }
                if (proposal.getString("state") == "awaiting_review" && currentPlan) {
                    if (proposal.has("compaction_action") && contract != null)
                        Button({ confirmation = "apply_compaction" to proposal },
                            enabled = !pending && revision == contract.toString(2)) {
                            Text(proposal.getString("compaction_action"))
                        }
                    if (eligible) Button({ confirmation = "accept" to proposal }, enabled = !pending) { Text("Accept plan") }
                    Button({ confirmation = "reject" to proposal }, enabled = !pending) { Text("Reject plan") }
                }
            }
        }
    }
    confirmation?.let { (operation, proposal) ->
        AlertDialog(onDismissRequest = { confirmation = null },
            title = { Text("Confirm objective action") },
            text = { Text(when (operation) {
                "launch" -> "Authorize the exact reviewed request."
                "apply_compaction" -> "Save a new evidence revision and review clarification answers again."
                "accept" -> "Execution requires separate authorization."
                else -> "This updates your saved objective or proposal."
            }) },
            confirmButton = { Button({
                confirmation = null
                if (operation == "launch") executionChoice?.let { send(operation, it) }
                else if (proposal == null) send(operation)
                else send(operation, JSONObject().apply {
                    if (operation == "apply_compaction") put("request_id", UUID.randomUUID().toString())
                }.put("proposal_id", proposal.getString("id"))
                    .put("version", proposal.getInt("intake_version")).put("digest", proposal.getString("digest"))
                    .put("confirmed", true))
            }) { Text("Confirm") } },
            dismissButton = { Button({ confirmation = null }) { Text("Back") } })
    }
}

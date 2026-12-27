package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private fun graphText(node:JSONObject,key:String):String?=if(node.isNull(key))null else node.getString(key)

private data class PendingGraphAction(
    val operation:String,val workspace:String,val actor:String,val root:String,val node:String,val digest:String,
    val action:String,val objective:String,val tool:String?,val input:String?,val family:String?,val prompt:String?,
    val seed:Int?,val after:String
){
    constructor(operation:String,snapshot:JSONObject,node:JSONObject):this(
        operation,snapshot.getString("workspace_id"),snapshot.getString("actor_id"),snapshot.getString("id"),
        node.getString("id"),snapshot.getString("graph_digest"),node.getString("action"),node.getString("objective"),
        graphText(node,"tool"),graphText(node,"input"),graphText(node,"family"),graphText(node,"prompt"),
        if(node.isNull("seed"))null else node.getInt("seed"),node.getJSONArray("after").toString())
    val isCancellation:Boolean get()=operation in setOf("cancel_node","cancel_branch")
    val title:String get()=when(operation){
        "authorize_nodes"->"Authorize exact node?"
        "revoke_node_authorization"->"Revoke node authorization?"
        "cancel_branch"->"Cancel graph branch?"
        else->"Cancel graph node?"
    }
    val explanation:String get()=when(operation){
        "authorize_nodes"->"Allow this fixed input to run when its approved dependencies and resources are ready. This grants no model, media or external-action permission."
        "revoke_node_authorization"->"Revoke this node's automatic authorization for this exact graph. Work already admitted may require cancellation or reconciliation."
        "cancel_branch"->"Cancel this node and its dependent branch, including work awaiting admission. Final synthesis remains available for other eligible released evidence unless it is the selected node. In-flight work may still settle or require reconciliation."
        else->"Cancel this exact node, including work awaiting admission, and revoke its automatic authorization. In-flight work may still settle or require reconciliation."
    }
}

private fun graphStateLabel(state:String):String=when(state){
    "none","not_authorized"->"Not authorized"
    "authorized"->"Authorized"
    "revoked"->"Revoked"
    "waiting_for_dependencies"->"Waiting for dependencies"
    "waiting_for_resources"->"Waiting for resources"
    "awaiting_additional_approval","awaiting_authorization","awaiting_approval"->"Awaiting additional approval"
    "queued"->"Queued"
    "running"->"Running"
    "released"->"Released"
    "failed"->"Failed"
    "cancelled"->"Cancelled"
    "reconciliation_required","awaiting_reconciliation"->"Reconciliation required"
    else->state.replace('_',' ').replaceFirstChar{it.uppercase()}
}

@Composable
fun ObjectiveRouting(api:NativeApi, workspace:String, back:()->Unit) {
    val scope=rememberCoroutineScope()
    var objective by remember(workspace,api){mutableStateOf("")}
    var stopping by remember(workspace,api){mutableStateOf<String?>(null)}
    var joinReleased by remember(workspace,api){mutableStateOf(false)}
    var graphOutline by remember(workspace,api){mutableStateOf(false)}
    var reviewedBody by remember(workspace,api){mutableStateOf<String?>(null)}
    var reviewedEndpoint by remember(workspace,api){mutableStateOf("routes")}
    var source by remember(workspace,api){mutableStateOf("")}
    var preference by remember(workspace,api){mutableStateOf("local")}
    var delay by remember(workspace,api){mutableStateOf("0")}
    var seconds by remember(workspace,api){mutableStateOf("300")}
    var mediaCompletionSeconds by remember(workspace,api){mutableStateOf("3060")}
    var maximum by remember(workspace,api){mutableStateOf("256")}
    var total by remember(workspace,api){mutableStateOf("")}
    var report by remember(workspace,api){mutableStateOf<JSONObject?>(null)}
    var notice by remember(workspace,api){mutableStateOf("")}
    var busy by remember(workspace,api){mutableStateOf(false)}
    var selectedMediaRoute by remember(workspace,api){mutableStateOf("")}
    var selectedMediaSource by remember(workspace,api){mutableStateOf("")}
    var selectedCaptionSource by remember(workspace,api){mutableStateOf("")}
    var pendingGraphAction by remember(workspace,api){mutableStateOf<PendingGraphAction?>(null)}
    var graphCancellationReceipt by remember(workspace,api){mutableStateOf<JSONObject?>(null)}
    var graphGrantReceipt by remember(workspace,api){mutableStateOf<JSONObject?>(null)}
    var inferenceConsents by remember(workspace,api){mutableStateOf<Set<String>>(emptySet())}
    var transferConsents by remember(workspace,api){mutableStateOf<Set<String>>(emptySet())}
    var mediaConsent by remember(workspace,api){mutableStateOf(false)}
    val requestOwner=remember(workspace,api){Any()}
    val currentRequestOwner by rememberUpdatedState(requestOwner)
    var activeRequest by remember(workspace,api){mutableStateOf<Job?>(null)}
    DisposableEffect(requestOwner){onDispose{activeRequest?.cancel()}}

    fun changeGraphNode(pending:PendingGraphAction){
        if(busy)return
        val snapshot=report
        val nodes=snapshot?.optJSONArray("nodes")?:JSONArray()
        val node=(0 until nodes.length()).map{nodes.getJSONObject(it)}.firstOrNull{it.optString("id")==pending.node}
        if(snapshot==null || node==null || pending.workspace!=workspace || snapshot.optString("workspace_id")!=pending.workspace ||
            snapshot.optString("actor_id")!=pending.actor || snapshot.optString("id")!=pending.root ||
            snapshot.optString("graph_digest")!=pending.digest || snapshot.optString("state")!="bound" ||
            node.optString("action")!=pending.action || node.optString("objective")!=pending.objective ||
            graphText(node,"tool")!=pending.tool || graphText(node,"input")!=pending.input ||
            graphText(node,"family")!=pending.family || graphText(node,"prompt")!=pending.prompt ||
            (if(node.isNull("seed"))null else node.getInt("seed"))!=pending.seed ||
            node.optJSONArray("after")?.toString()!=pending.after ||
            pending.operation !in setOf("authorize_nodes","revoke_node_authorization","cancel_node","cancel_branch")){
            notice="The reviewed graph changed. Refresh it before changing this node."
            return
        }
        if(pending.operation=="authorize_nodes" && (pending.action !in setOf("tool","knowledge") ||
            pending.tool==null || pending.input==null || !node.isNull("job_id") || node.optBoolean("auto_authorized") ||
            node.optBoolean("cancellation_requested") || node.optString("state")=="cancelled")){
            notice="This node is no longer eligible for fixed-input authorization. Refresh its state."
            return
        }
        if(pending.operation=="revoke_node_authorization" && !node.optBoolean("grant_revocable",node.optBoolean("auto_authorized"))){
            notice="The automatic authorization changed. Refresh its state before revoking."
            return
        }
        busy=true;report=null;reviewedBody=null;stopping=null;graphCancellationReceipt=null
        graphGrantReceipt=null;inferenceConsents=emptySet();transferConsents=emptySet();mediaConsent=false
        notice=if(pending.isCancellation)"Requesting graph cancellation…" else "Updating graph authorization…"
        activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==pending.actor)
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                val body=JSONObject().put("operation",pending.operation).put("id",pending.root)
                    .put("graph_root",pending.root).put("graph_digest",pending.digest).put("consent",true)
                if(pending.operation=="authorize_nodes")body.put("graph_nodes",JSONArray().put(pending.node))
                else body.put("graph_node",pending.node)
                val result=JSONObject(api.templateCommand(pending.workspace,pending.actor,"routes",body))
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                require(result.getString("workspace_id")==pending.workspace && result.getString("actor_id")==pending.actor &&
                    result.getString("id")==pending.root && result.getString("graph_digest")==pending.digest &&
                    result.getString("operation")==pending.operation)
                if(pending.operation=="authorize_nodes"){
                    val granted=result.getJSONArray("graph_nodes")
                    require(granted.length()==1 && granted.getString(0)==pending.node)
                }else require(result.getString("graph_node")==pending.node)
                require(api.approvalIdentity()==pending.actor)
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                if(pending.isCancellation){
                    val selectedJson=result.getJSONArray("cancelled_nodes")
                    val selected=(0 until selectedJson.length()).map{selectedJson.getString(it)}
                    val known=(0 until nodes.length()).map{nodes.getJSONObject(it)}
                    val finalNodeId=report?.optString("final_node_id","")?.takeIf{it.isNotEmpty()} ?: known.lastOrNull()?.getString("id") ?: "finish"
                    require(selected.isNotEmpty() && selected.size<=15 && selected.distinct().size==selected.size &&
                        pending.node in selected && selected.all{id->known.any{it.getString("id")==id}} &&
                        (pending.operation!="cancel_node" || selected==listOf(pending.node)) &&
                        (pending.node==finalNodeId || finalNodeId !in selected))
                    val jobs=result.getJSONArray("cancellations")
                    val receipts=(0 until jobs.length()).map{jobs.getJSONObject(it)}
                    require(receipts.map{it.getString("job_id")}.distinct().size==receipts.size && receipts.all{item->
                        val job=item.getString("job_id")
                        UUID.fromString(job).toString()==job.lowercase() && item.getString("node") in selected &&
                            known.any{it.getString("id")==item.getString("node") &&
                                (it.isNull("job_id") || it.getString("job_id")==job)}
                    })
                    graphCancellationReceipt=result;report=result
                    val refreshed=JSONObject(api.templateCommand(pending.workspace,pending.actor,"routes",
                        JSONObject().put("operation","graph").put("id",pending.root)))
                    currentCoroutineContext().ensureActive()
                    if(currentRequestOwner!==requestOwner)return@launch
                    require(refreshed.getString("id")==pending.root && refreshed.getString("workspace_id")==pending.workspace &&
                        refreshed.getString("actor_id")==pending.actor && refreshed.getString("graph_digest")==pending.digest &&
                        refreshed.getString("state")=="bound" && refreshed.optJSONArray("nodes")!=null &&
                        api.approvalIdentity()==pending.actor)
                    currentCoroutineContext().ensureActive()
                    if(currentRequestOwner!==requestOwner)return@launch
                    report=refreshed
                    notice="Cancellation recorded for the selected nodes. Graph state refreshed from the server."
                }else{
                    val refreshed=result.getJSONArray("nodes")
                    require(result.getString("state")=="bound" &&
                        (0 until refreshed.length()).any{refreshed.getJSONObject(it).getString("id")==pending.node})
                    report=result
                    notice="Graph authorization state refreshed from the server."
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                val currentActor=try{api.approvalIdentity()}catch(e:CancellationException){throw e}catch(_:Exception){null}
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner===requestOwner){
                    if(currentActor!=pending.actor){
                        report=null;graphCancellationReceipt=null
                        notice="The session changed. Reopen the graph with the current account before another action."
                    }else notice=if(graphCancellationReceipt==null)
                        "Operation outcome is not confirmed. Refresh history and reopen the graph before another action."
                        else "Cancellation was recorded, but the current graph could not be refreshed. Review the receipt and refresh the graph."
                }
            }finally{if(currentRequestOwner===requestOwner)busy=false}
        }
    }

    fun send(action:String,digest:String?=null,root:String?=null,graphRoot:String?=null,node:String?=null,planDigest:String?=null,
        requestId:String?=null,mediaRoute:JSONObject?=null,mediaSource:String?=null,mediaCaptionSource:String?=null){
        stopping=null
        if(busy)return
        busy=true
        val previous=report
        val savedReview=reviewedBody
        val savedEndpoint=reviewedEndpoint
        val approvedInference=inferenceConsents
        val approvedTransfer=transferConsents
        val approvedMedia=mediaConsent
        reviewedBody=null
        graphCancellationReceipt=null
        graphGrantReceipt=null;inferenceConsents=emptySet();transferConsents=emptySet();mediaConsent=false
        report=null
        notice="Contacting workspace…"
        activeRequest=scope.launch {
            try {
                val actor=api.approvalIdentity()
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                if(root!=null || graphRoot!=null || digest!=null){
                    val snapshot=checkNotNull(previous)
                    require(snapshot.getString("actor_id")==actor && snapshot.getString("workspace_id")==workspace)
                }
                if(graphRoot!=null && node!=null && planDigest!=null){
                    val snapshot=checkNotNull(previous)
                    val nodes=snapshot.optJSONArray("nodes")?:JSONArray()
                    require(snapshot.getString("graph_digest")==planDigest &&
                        ((snapshot.optString("id")==graphRoot && (0 until nodes.length()).any{nodes.getJSONObject(it).getString("id")==node}) ||
                        (snapshot.optString("graph_root")==graphRoot && snapshot.optString("graph_node")==node)))
                }
                val id=if(root!=null){require(previous?.getString("actor_id")==actor);root}else if(requestId!=null){requestId}else if(digest==null) UUID.randomUUID().toString() else {
                    val preview=checkNotNull(previous)
                    require(preview.getString("actor_id")==actor)
                    preview.getString("id")
                }
                var body=JSONObject().put("operation",action).put("id",id)
                if(root!=null){body.put("consent",action=="stop"||action=="bind_graph");if(planDigest!=null)body.put("graph_digest",planDigest)}
                else if(graphRoot!=null&&node!=null&&planDigest!=null){
                    body.put("graph_root",graphRoot).put("graph_node",node).put("graph_digest",planDigest)
                    val nodes=previous?.optJSONArray("nodes")?:JSONArray()
                    val target=previous?.optJSONObject("node")?.takeIf{it.optString("id")==node}
                        ?:(0 until nodes.length()).map{nodes.getJSONObject(it)}.firstOrNull{it.optString("id")==node}
                    if(target?.optString("action")=="media" && target?.optString("prompt")=="captions-stream"){
                        val completion=requireNotNull(mediaCompletionSeconds.toIntOrNull())
                        require(completion in 60..3060)
                        body.put("media_completion_seconds",completion)
                    }
                    if(mediaRoute!=null)body.put("media_route",mediaRoute)
                    if(mediaSource!=null)body.put("media_source_token",mediaSource)
                    if(mediaCaptionSource!=null)body.put("media_caption_source_token",mediaCaptionSource)
                }
                else if(action!="history"){
                    body.put("objective",objective).put("seconds",seconds.toInt()).put("delay",delay.toInt()).put("max_output",maximum.toInt())
                        .put("preference",if(preference=="hosted")"gemini" else preference).put("graph_outline",graphOutline)
                    if(source.isNotBlank())body.put("source_id",source.trim()).put("join_released",preference=="local"&&joinReleased)
                    if(total.isNotEmpty())body.put("aggregate_total_limit",total.toInt())
                }
                var endpoint=when {
                    root!=null||graphRoot!=null->"routes"
                    preference=="local" && source.isBlank()->"localRoutes"
                    preference=="hosted" && source.isBlank()->"hostedRoutes"
                    else->"routes"
                }
                var grantKind:String?=null
                var grantProvider:String?=null
                if(digest!=null){
                    val snapshot=checkNotNull(previous)
                    val candidates=snapshot.optJSONArray("routes")?:JSONArray()
                    val candidate=(0 until candidates.length()).map{candidates.getJSONObject(it)}.firstOrNull{it.optString("decision")==digest}
                    require(snapshot.optString("decision")==digest ||
                        candidate!=null)
                    body=JSONObject(checkNotNull(savedReview))
                    require(body.getString("id")==id && (!body.has("workspace_id") || body.getString("workspace_id")==workspace))
                    require(action=="submit" && body.getString("operation")=="preview")
                    if(!body.isNull("graph_root")){
                        require(listOf("graph_root","graph_node","graph_digest").all{snapshot.getString(it)==body.getString(it)})
                    }
                    if(candidate!=null && candidate.optString("provider") in setOf("local","gemini")){
                        val provider=candidate.getString("provider")
                        require(digest in approvedInference && (provider!="gemini" || digest in approvedTransfer))
                        if(!body.isNull("graph_root")){
                            val review=candidate.getJSONObject("model_review")
                            val selection=review.getJSONObject("selection")
                            require(review.getString("workspace_id")==workspace && review.getString("actor_id")==actor &&
                                review.getString("request_id")==id && review.getString("root_id")==body.getString("graph_root") &&
                                review.getString("node")==body.getString("graph_node") && review.getString("graph_digest")==body.getString("graph_digest") &&
                                selection.getString("action")==provider && selection.getString("prompt")==candidate.getString("prompt"))
                            grantKind="model";grantProvider=provider
                            if(provider=="gemini")body.put("context_transfer_consent",true)
                        }
                    }else if(snapshot.optString("operation_kind")=="media"){
                        require(approvedMedia && !body.isNull("graph_root"))
                        grantKind="media";grantProvider="local_media"
                    }
                    body.put("operation","submit").put("decision",digest).put("consent",true)
                    endpoint=savedEndpoint
                }
                val result=JSONObject(api.templateCommand(workspace,actor,endpoint,body))
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                require(result.getString("id")==id && result.getString("workspace_id")==workspace &&
                    result.getString("actor_id")==actor)
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive()
                if(currentRequestOwner!==requestOwner)return@launch
                if(graphRoot!=null && node!=null && planDigest!=null){
                    require(result.getString("graph_digest")==planDigest && result.getString("graph_node")==node &&
                        result.getString("graph_root")==graphRoot)
                }
                if(action=="bind_graph")require(result.getString("graph_digest")==planDigest)
                if(action=="stop")notice="Stop requested. Sent requests still require settlement."
                else if(digest!=null && grantKind!=null){
                    require(result.getString("decision")==digest && result.getString("operation_kind")==grantKind &&
                        result.getString("provider")==grantProvider &&
                        listOf("graph_root","graph_node","graph_digest").all{result.getString(it)==body.getString(it)} &&
                        result.getString("authorization_state") in setOf("authorized","revoked","expired") &&
                        Regex("^[a-f0-9]{64}$").matches(result.getString("grant_digest")) && result.getString("expires_at").isNotBlank())
                    val graph=result.getJSONObject("graph")
                    val nodes=graph.getJSONArray("nodes")
                    val ids=(0 until nodes.length()).map{nodes.getJSONObject(it).getString("id")}
                    require(graph.getString("workspace_id")==workspace && graph.getString("actor_id")==actor &&
                        graph.getString("id")==body.getString("graph_root") && graph.getString("state")=="bound" &&
                        Regex("^[a-f0-9]{64}$").matches(graph.getString("graph_digest")) && nodes.length() in 2..15 &&
                        ids.toSet().size==ids.size && (graph.getString("graph_digest")!=body.getString("graph_digest") || body.getString("graph_node") in ids))
                    graphGrantReceipt=result;report=graph
                    notice="Exact "+grantKind+" authorization confirmed: "+graphStateLabel(result.getString("authorization_state"))+". Current graph activity is refreshed."
                }
                else if(digest==null){
                    if(action=="preview"){reviewedBody=body.toString();reviewedEndpoint=endpoint}
                    report=result
                    notice=result.optString("strategy")+" "+result.optString("reason")
                } else {
                    require(result.optString("decision")==digest)
                    notice=id+" · "+result.optString("state")+". Open run history for activity and cancellation."
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {if(currentRequestOwner===requestOwner)notice="Route unavailable or changed. Read history before resubmitting."}
            finally{if(currentRequestOwner===requestOwner)busy=false}
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
        OutlinedButton(back,enabled=!busy){Text("Back to workspace")}
        Text("Objective routing",style=MaterialTheme.typography.titleLarge)
        ObjectiveIntake(api, workspace)
        SelectionContainer { Text(notice) }
        val view=report
        if(view==null && !busy){
            OutlinedTextField(objective,{objective=it},label={Text("Objective")})
            Row { Checkbox(graphOutline,{graphOutline=it});Text("Draft a private model-generated graph") }
            OutlinedTextField(source,{source=it;if(it.isNotBlank() && preference=="hosted")preference="gemini"},label={Text("Routed run or workflow occurrence ID")})
            if(source.isNotBlank() && preference=="local"){
                Row {
                    androidx.compose.material3.Checkbox(joinReleased,{joinReleased=it})
                    Text("Synthesize with up to three released sibling branches")
                }
            }
            listOf("local" to "Local only","auto" to "Both, prefer local","gemini" to "Both, prefer Gemini","hosted" to "Gemini only").filter { it.first!="hosted" || source.isBlank() }.forEach{(key,label)->
                Row { RadioButton(preference==key,{preference=key}); Text(label) }
            }
            OutlinedTextField(delay,{delay=it},label={Text("Delay after approval in seconds (0 to 180)")})
            OutlinedTextField(seconds,{seconds=it},label={Text("Deadline including delay (30 to 300 seconds)")})
            OutlinedTextField(maximum,{maximum=it},label={Text("Output tokens (1 to 512)")})
            OutlinedTextField(total,{total=it},label={Text("Hosted ceiling for root or next allocation")})
            Button({send("preview")},enabled=objective.isNotBlank()){Text("Preview exact request")}
        }
        OutlinedButton({send("history")},enabled=!busy){Text("Refresh history and capabilities")}
        if(view!=null){
            OutlinedButton({report=null;reviewedBody=null;notice="";graphGrantReceipt=null;inferenceConsents=emptySet();transferConsents=emptySet();mediaConsent=false},enabled=!busy){Text("Change objective or route")}
            graphGrantReceipt?.takeIf{it.optString("graph_root")==view.optString("id")}?.let{receipt->
                Text("Confirmed "+receipt.getString("operation_kind")+" authorization",style=MaterialTheme.typography.titleMedium)
                Text("Authorization: "+graphStateLabel(receipt.getString("authorization_state"))+" · Provider: "+receipt.getString("provider"))
                Text("Expires: "+receipt.getString("expires_at"))
                SelectionContainer { Text("Request: "+receipt.getString("id")+" · Node: "+receipt.getString("graph_node")) }
                SelectionContainer { Text("Reviewed graph: "+receipt.getString("graph_digest")+" · Review: "+receipt.getString("decision")+" · Grant: "+receipt.getString("grant_digest")) }
                Text("This authorization permits only the reviewed operation. Current admission, job identity and execution state appear in the refreshed graph.")
                if(receipt.getString("graph_digest")!=view.getString("graph_digest")){
                    Text("The graph revision changed after this review. This receipt belongs to the reviewed revision; the current graph shows its own authorization state.")
                }
            }
            view.optJSONArray("nodes")?.let { nodes->
                RootResources(api,workspace,view.getString("actor_id"),view.getString("id"),graphText(view,"graph_digest"))
                if(view.optString("state")=="bound")key("adapt:"+view.getString("id")+":"+view.getString("graph_digest")){
                    GraphAdaptation(api,workspace,view.getString("actor_id"),view.getString("id")){graph,message->
                        if(graph.optString("workspace_id")==workspace && graph.optString("actor_id")==view.getString("actor_id") && graph.optString("id")==view.getString("id")){
                            report=graph;graphGrantReceipt=null;notice=message
                        }
                    }
                }
                Text("Reviewed graph · "+view.getString("state")+" · objective "+view.optString("objective_state","not reported"))
                val revision=view.optInt("graph_revision")
                if(revision in 1..8)Text("Graph revision $revision")
                Text("Binding a plan grants no execution permission. You may separately authorize the displayed fixed input of a pure tool or knowledge node. Model and media operations need their own exact review.")
                view.optJSONObject("authorization_overview")?.let { authority ->
                    if(authority.has("state") && authority.has("current_grants") && authority.has("pending_nodes") && authority.has("nodes_requiring_review"))
                        Text("Authorization: "+graphStateLabel(authority.getString("state"))+". Current grants: "+authority.getInt("current_grants")+" of "+authority.getInt("pending_nodes")+" pending nodes; exact review required: "+authority.getInt("nodes_requiring_review")+".")
                }
                view.optJSONArray("objective_waits")?.let { waits ->
                    if(waits.length()>0)Text("Current branch waits (may overlap): "+(0 until waits.length()).joinToString("; ") { graphStateLabel(waits.getString(it)) }+".")
                }
                if(!view.isNull("reconciliation_reason"))Text("Reconciliation: "+graphStateLabel(view.getString("reconciliation_reason"))+". Uncertain attempts cannot be replayed.")
                if(view.optBoolean("execution_history_erased"))Text("Some retained attempts were erased. Historical states do not establish current execution or released evidence.")
                if(view.optBoolean("omitted_work"))Text("Some original work was omitted or unavailable.")
                if(view.optBoolean("synthesis_history_unavailable"))Text("Prior release unavailable. Continuation blocked.")
                SourceReferences(view.optJSONArray("citation_review"))
                if (view.isNull("citation_review")) view.optJSONArray("missing_citations")?.let { ids ->
                    if(ids.length()>0) Text("Missing source citations · "+ids.join(", "))
                }
                view.optJSONArray("synthesis_parts")?.let { parts ->
                    repeat(parts.length()) { i ->
                        val part=parts.getJSONObject(i)
                        Text(part.getString("node")+" · "+part.getString("finish_reason")+" · "+
                            part.getInt("prompt_tokens")+" input and "+part.getInt("completion_tokens")+" output tokens")
                        Text(part.getString("text"))
                        Text("Receipt "+part.getString("job_id"))
                        if(!part.isNull("manifest_digest"))Text("Manifest SHA-256 "+part.getString("manifest_digest"))
                    }
                }
                if(view.optBoolean("synthesis_output_limited"))Text("Final synthesis reached its output token limit. In adaptive plans, select Final synthesis and propose a continuation. Accept the plan, then review the new local model, token budget and resources before authorizing.")
                repeat(nodes.length()){i->
                    val n=nodes.getJSONObject(i)
                    Text(if(n.getString("id")==(view.optString("final_node_id").ifEmpty{"finish"}))"Final synthesis" else n.getString("action")).let { roleLabel ->
                        Text(n.getString("id")+" · "+roleLabel+" · "+
                            (if(!n.isNull("status_label"))n.getString("status_label") else graphStateLabel(n.optString("execution_status",n.getString("state")))))
                    }
                    Text("Authorization: "+graphStateLabel(n.optString("authorization_status",n.optString("auto_authorization_state","not_authorized"))))
                    SelectionContainer { Text(n.getString("objective")) }
                    Text("Dependencies: "+n.getJSONArray("after").toString()+" · output cap "+n.getInt("max_output"))
                    if(!n.isNull("when"))Text("Condition · "+n.getJSONObject("when").toString())
                    if(!n.isNull("tool"))Text("Tool · "+n.getString("tool"))
                    if(!n.isNull("input"))SelectionContainer { Text(n.getString("input")) }
                    if(n.optString("action")=="media"){
                        if(!n.isNull("job_id"))Text(neuralExecutionLabel(n.optJSONObject("neural_execution"),n.getString("job_id")))
                        if(!n.isNull("neural_replacement_reason"))Text("Neural replacement: "+
                            n.getString("neural_replacement_reason").replace('_',' '))
                        if(!n.isNull("family"))Text("Media family · "+n.getString("family"))
                        if(!n.isNull("prompt"))SelectionContainer { Text(n.getString("prompt")) }
                        if(!n.isNull("seed"))Text("Seed · "+n.getInt("seed"))
                    }
                    if(!n.isNull("skipped_dependencies"))Text("Skipped · "+n.getJSONArray("skipped_dependencies").toString())
                    if(!n.isNull("unavailable_dependencies"))Text("Unavailable · "+n.getJSONArray("unavailable_dependencies").toString())
                    if(!n.isNull("pending_dependencies"))Text("Pending · "+n.getJSONArray("pending_dependencies").toString())
                    if(!n.isNull("uncertain_dependencies"))Text("Uncertain · "+n.getJSONArray("uncertain_dependencies").toString())
                    val erased=n.optBoolean("attempt_erased")
                    if(erased)Text("Erased attempt · Historical state: "+(if(n.isNull("erased_attempt_state"))"unknown" else n.getString("erased_attempt_state"))+". No current job or reusable result.")
                    else if(!n.isNull("execution_state"))Text("Execution · "+n.getString("execution_state"))
                    if(!n.isNull("join_notice"))Text(n.getString("join_notice"))
                    if(!n.isNull("status_reason"))Text(n.getString("status_reason"))
                    else if(!n.isNull("blocked_reason"))Text(n.getString("blocked_reason"))
                    val cancelled=n.optBoolean("cancellation_requested") || n.optString("state")=="cancelled"
                    if(n.optBoolean("cancellation_requested"))Text("Cancellation requested")
                    if(view.optString("state")=="bound" && !view.isNull("graph_digest")){
                        val authorized=n.optBoolean("auto_authorized")
                        val revocable=n.optBoolean("grant_revocable",authorized)
                        if(revocable || (!erased && !authorized && n.isNull("job_id") && !cancelled && n.optString("action") in setOf("tool","knowledge") &&
                            !n.isNull("tool") && !n.isNull("input"))){
                            Button({
                                pendingGraphAction=PendingGraphAction(if(revocable)"revoke_node_authorization" else "authorize_nodes",view,n)
                            },enabled=!busy){Text(if(revocable)"Revoke node authorization" else "Authorize this exact fixed input")}
                        }
                        if(!erased && !cancelled && (n.isNull("job_id") || n.optString("state") in setOf("queued","running"))){
                            Button({pendingGraphAction=PendingGraphAction("cancel_node",view,n)},enabled=!busy){
                                Text(if(n.optBoolean("pending_continuation"))"Decline continuation and cancel node" else "Cancel node")
                            }
                        }
                        if(n.getString("id")!=(view.optString("final_node_id").ifEmpty{"finish"}))Button({pendingGraphAction=PendingGraphAction("cancel_branch",view,n)},enabled=!busy){
                            Text("Cancel graph branch")
                        }
                    }
                    if(!n.isNull("job_id"))Text(n.getString("job_id"))
                    if(n.getBoolean("ready") && !n.optBoolean("join_overflow") && !cancelled && !erased)Button({
                        selectedMediaRoute="";selectedMediaSource="";selectedCaptionSource=""
                        send("preview",graphRoot=view.getString("id"),node=n.getString("id"),planDigest=view.getString("graph_digest"))
                    }){Text("Review exact node route")}
                }
                if(view.getString("state")=="review")Button({send("bind_graph",root=view.getString("id"),planDigest=view.getString("graph_digest"))}){Text("Bind this reviewed plan (no inference)")}
                OutlinedButton({send("graph",root=view.getString("id"))}){Text("Refresh graph")}
            }
            if(view.optString("strategy")=="graph" && view.optString("operation_kind")=="tool" && !view.isNull("node")){
                val node=view.getJSONObject("node")
                Text("Review exact graph tool or knowledge node")
                Text(view.optString("signal"))
                SelectionContainer { Text(node.getString("objective")) }
                Text("Action · "+node.getString("action")+" · "+node.optString("tool"))
                if(!node.isNull("input"))SelectionContainer { Text(node.getString("input")) }
                Text("Dependencies · "+node.getJSONArray("after").toString())
                Button({send("submit",view.getString("decision"))},enabled=!view.isNull("decision")){Text("Approve and run this exact node")}
            }
            val cancellationReceipt=graphCancellationReceipt
            if(cancellationReceipt!=null && cancellationReceipt.optString("id")==view.optString("id")){
                Text("Cancellation receipts")
                Text("Selected nodes · "+cancellationReceipt.getJSONArray("cancelled_nodes").toString())
                SelectionContainer { Text("Reviewed graph · "+cancellationReceipt.getString("graph_digest")) }
                val cancellations=cancellationReceipt.getJSONArray("cancellations")
                repeat(cancellations.length()){i->
                    val item=cancellations.getJSONObject(i)
                    Text(item.optString("node")+" · "+item.optString("state")+" · "+item.optString("job_id"))
                }
                OutlinedButton({send("graph",root=view.getString("id"))}){Text("Refresh graph after cancellation")}
            }
            if(view.optString("strategy")=="graph" && view.optString("operation_kind")=="media" && !view.isNull("node")){
                val node=view.getJSONObject("node")
                Text("Review registered media operation")
                Text(view.optString("signal"))
                SelectionContainer { Text(node.optString("objective")) }
                Text("Family · "+node.optString("family")+" · Operation · "+node.optString("prompt")+" · Seed · "+node.optInt("seed"))
                Text("Dependencies · "+node.optJSONArray("after").toString())
                val routes=view.optJSONArray("media_routes")?:org.json.JSONArray()
                val sources=view.optJSONArray("media_sources")?:org.json.JSONArray()
                val captions=view.optJSONArray("caption_sources")?:org.json.JSONArray()
                if(view.optString("state")=="eligible" && !view.isNull("decision")){
                    val selection=view.optJSONObject("selection")
                    val selectedRoute=selection?.optJSONObject("route")
                    Text("Deployment · "+(selectedRoute?.optString("model")?: ""))
                    Text("Source · "+(selection?.optJSONObject("source")?.optString("title")?: "No source (generation)"))
                    Text("Caption sidecar · "+(selection?.optJSONObject("caption")?.optString("title")?: "None"))
                    if(node.optString("prompt")=="captions-stream"){
                        Text("Reviewed streaming completion window: "+(reviewedBody?.let{JSONObject(it).getInt("media_completion_seconds")})+" seconds. The exact execution contract binds the source ranges and separate resource ceilings.")
                    }
                    SelectionContainer { Text(selection?.toString(2)?:"Exact selection unavailable") }
                    SelectionContainer { Text("Objective: "+view.getString("graph_root")+" · Node: "+view.getString("graph_node")+" · Graph: "+view.getString("graph_digest")) }
                    Row {
                        Checkbox(mediaConsent,{mediaConsent=it},enabled=!busy)
                        Text("Authorize only this exact model, artifact, device, sources, parameters, output constraints and resource ceiling until the displayed expiry")
                    }
                    Text("The controller may admit this operation when its dependencies and resources are ready.")
                    Button({send("submit",view.getString("decision"))},enabled=!busy && mediaConsent && selection!=null){Text("Authorize this exact media operation")}
                    Button({send("preview",graphRoot=view.getString("graph_root"),node=view.getString("graph_node"),
                        planDigest=view.getString("graph_digest"),requestId=view.getString("id"))}){Text("Change media selection")}
                }else{
                    if(node.optString("prompt")=="captions-stream"){
                        OutlinedTextField(mediaCompletionSeconds,{mediaCompletionSeconds=it},enabled=!busy,singleLine=true,
                            label={Text("Streaming completion window in seconds (60–3060)")})
                        Text("This separate window applies only to the reviewed PCM stream. The backend requires enough time for every bounded range and final publication; existing model and media deadlines keep their own limits.")
                    }
                    Text("Registered deployments")
                    repeat(routes.length()){i->
                        val route=routes.getJSONObject(i)
                        Row {
                            RadioButton(selectedMediaRoute==i.toString(),{selectedMediaRoute=i.toString()})
                            Text(route.optString("model")+" · "+route.optString("revision")+" · "+route.optString("device")+
                                " · "+route.optInt("memory_mib")+" MiB")
                        }
                    }
                    if(view.optBoolean("requires_source")){
                        Text("Private source versions")
                        repeat(sources.length()){i->
                            val source=sources.getJSONObject(i)
                            Row {
                                RadioButton(selectedMediaSource==source.optString("token"),{selectedMediaSource=source.optString("token")})
                                Text(source.optString("title")+" · "+source.optString("mime")+" · "+source.optInt("size")+" bytes")
                            }
                        }
                    }
                    if(captions.length()>0){
                        Text("Optional caption sidecar")
                        Row { RadioButton(selectedCaptionSource.isEmpty(),{selectedCaptionSource=""});Text("None") }
                        repeat(captions.length()){i->
                            val source=captions.getJSONObject(i)
                            Row {
                                RadioButton(selectedCaptionSource==source.optString("token"),{selectedCaptionSource=source.optString("token")})
                                Text(source.optString("title")+" · "+source.optString("mime")+" · "+source.optInt("size")+" bytes")
                            }
                        }
                    }
                    Button({
                        val index=selectedMediaRoute.toIntOrNull()
                        if(index!=null && index in 0 until routes.length() &&
                            (!view.optBoolean("requires_source") || selectedMediaSource.isNotEmpty())){
                            send("preview",graphRoot=view.getString("graph_root"),node=view.getString("graph_node"),
                                planDigest=view.getString("graph_digest"),requestId=view.getString("id"),
                                mediaRoute=routes.getJSONObject(index),mediaSource=selectedMediaSource.takeIf{it.isNotEmpty()},
                                mediaCaptionSource=selectedCaptionSource.takeIf{it.isNotEmpty()})
                        }
                    },enabled=selectedMediaRoute.isNotEmpty() && (!view.optBoolean("requires_source") || selectedMediaSource.isNotEmpty()) &&
                        (node.optString("prompt")!="captions-stream" || mediaCompletionSeconds.toIntOrNull()?.let{it in 60..3060}==true)){
                        Text("Preview exact media selection")
                    }
                }
            }
            view.optJSONArray("routes")?.let { routes->
                repeat(routes.length()){ i->
                    val r=routes.getJSONObject(i)
                    if(r.optString("provider")!="local_tool"){
                    Text(r.getString("model")+" · "+r.getString("state"))
                    Text(r.getString("reason"))
                    if(r.getString("provider")=="local"){
                        Text("Context: "+r.optString("context_state","unavailable"))
                        r.optJSONObject("context_profile")?.let{p->
                            Text("Advertised "+p.getInt("advertised")+" · configured "+p.getInt("configured")+
                                " · loaded "+p.getInt("loaded")+" · usable "+p.getInt("effective")+" tokens")
                            Text("Input bound "+r.getInt("context_input_bound")+" · reserved output "+r.getInt("context_output_reserved")+
                                " · remaining "+r.getInt("context_remaining")+" · registered output ceiling "+r.getInt("registered_output_ceiling"))
                        }
                    }
                    listOf("allocation","destination","health","deployment","context","max_output","slots","remaining","input_bound").forEach { key->
                        if(!r.isNull(key))Text(key+" · "+r.get(key).toString())
                    }
                    r.optJSONObject("prompt_measurement")?.let { measurement->
                        Text("Loaded tokenizer measurement")
                        SelectionContainer { Text(measurement.toString(2)) }
                    }
                    if(!r.isNull("decision")){
                        val decision=r.getString("decision")
                        SelectionContainer { Text(r.getString("prompt")) }
                        r.optJSONObject("model_review")?.let { review->
                            Text("Exact operation, payload, evidence and resource contract")
                            SelectionContainer { Text(review.toString(2)) }
                        }
                        if(r.getString("provider")=="gemini")Row {
                            Checkbox(decision in transferConsents,{allowed->transferConsents=if(allowed)transferConsents+decision else transferConsents-decision},enabled=!busy)
                            Text("Authorize transfer of this complete displayed payload and evidence to this Gemini destination, including token counting")
                        }
                        Row {
                            Checkbox(decision in inferenceConsents,{allowed->inferenceConsents=if(allowed)inferenceConsents+decision else inferenceConsents-decision},enabled=!busy)
                            Text("Authorize inference for this exact prompt, model, generation configuration and resource ceiling")
                        }
                        Button({send("submit",decision)},enabled=!busy && decision in inferenceConsents &&
                            (r.getString("provider")!="gemini" || decision in transferConsents)){
                            Text(if(view.isNull("graph_root"))"Submit this exact inference request" else "Authorize this exact model operation")
                        }
                    }
                    }
                }
            }
            view.optJSONArray("capabilities")?.let{ rows->
                repeat(rows.length()){i->val c=rows.getJSONObject(i);Text(c.getString("name")+" · "+c.getString("state")+" · "+c.getString("reason"))}
            }
            Text("Recent decisions")
            view.optJSONArray("history")?.let{ rows->
                repeat(rows.length()){i->
                    val h=rows.getJSONObject(i)
                    SelectionContainer { Text(h.getString("id")+" · "+h.getString("model")+" · "+h.getString("created_at")+" · "+h.getString("state")) }
                    if(!h.isNull("root_id"))Text("Root "+h.getString("root_id")+" · revision "+h.getInt("revision"))
                    Text("Eligible from "+h.getString("available_at"))
                    val stopped=h.optJSONObject("budget")?.isNull("stopped_at")==false
                    if(!h.isNull("root_id")&&h.optJSONObject("budget")?.optBoolean("graph_requested")==true){
                        OutlinedButton({send("graph",root=h.getString("root_id"))}){Text("Review graph")}
                    }
                    if(!h.isNull("root_id")&&!stopped){
                        val root=h.getString("root_id")
                        if(stopping==root){
                            Button({send("stop",root=root)}){Text("Confirm stopping all local and hosted branches")}
                            TextButton({stopping=null}){Text("Keep running")}
                        }else OutlinedButton({stopping=root}){Text("Stop objective")}
                    }
                    if(h.getString("state")=="succeeded"&&!stopped){
                        OutlinedButton({source=h.getString("id");if(preference=="hosted")preference="gemini";objective="";report=null}){Text("Use source in next preview")}
                    }
                }
            }
        }
    }
    pendingGraphAction?.let { pending ->
        AlertDialog(
            onDismissRequest={pendingGraphAction=null},
            title={Text(pending.title)},
            text={
                Column(Modifier.heightIn(max=420.dp).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
                    Text(pending.node+" · "+pending.action)
                    SelectionContainer { Text(pending.objective) }
                    Text("Dependencies: "+pending.after)
                    Text(pending.explanation)
                    if(pending.action in setOf("tool","knowledge")){
                        pending.tool?.let{Text("Tool: "+it)}
                        pending.input?.let{input->
                            Text("Exact fixed input")
                            SelectionContainer { Text(input.ifEmpty{"Empty input"}) }
                        }
                    }
                    if(pending.action=="media"){
                        pending.family?.let{Text("Media family: "+it)}
                        pending.prompt?.let{SelectionContainer { Text(it) }}
                        pending.seed?.let{Text("Seed: "+it)}
                    }
                    SelectionContainer { Text("Actor: "+pending.actor+"\nWorkspace: "+pending.workspace+
                        "\nObjective: "+pending.root+"\nGraph digest: "+pending.digest) }
                }
            },
            confirmButton={
                TextButton(onClick={
                    pendingGraphAction=null
                    changeGraphNode(pending)
                },enabled=!busy){Text(if(pending.isCancellation)"Confirm cancellation"
                    else if(pending.operation=="authorize_nodes")"Confirm authorization" else "Confirm revocation")}
            },
            dismissButton={TextButton(onClick={pendingGraphAction=null}){Text("Keep current state")}}
        )
    }
}

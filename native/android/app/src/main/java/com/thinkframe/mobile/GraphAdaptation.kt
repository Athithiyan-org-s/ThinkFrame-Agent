package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private fun adaptationRows(value:JSONObject,key:String):List<JSONObject> =value.optJSONArray(key)?.let{rows->(0 until rows.length()).map{rows.getJSONObject(it)}}?:emptyList()
private fun adaptationDigest(value:String)=Regex("^[a-f0-9]{64}$").matches(value)
private fun validateAdaptiveProposal(value:JSONObject,workspace:String,actor:String,root:String){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("root_id")==root &&
        UUID.fromString(value.getString("id")).toString()==value.getString("id") &&
        value.getInt("previous_revision") in 1..7 && value.getInt("revision")==value.getInt("previous_revision")+1 &&
        listOf("digest","previous_graph_digest","new_graph_digest","observation_digest").all{adaptationDigest(value.getString(it))} &&
        value.getString("status") in setOf("review_required","accepted","expired","erased","superseded","observation_changed","rejected") &&
        value.getJSONObject("authorization_state").getBoolean("plan_only") &&
        (value.getString("status")!="review_required" || value.optJSONObject("plan")!=null))
}
private fun validateAdaptation(value:JSONObject,workspace:String,actor:String,root:String){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("id")==root &&
        value.getInt("graph_revision") in 1..8 && adaptationDigest(value.getString("graph_digest")))
    if(value.getString("operation")=="graph_adaptation"){
        val proposals=value.getJSONArray("proposals");val history=value.getJSONArray("history")
        require(proposals.length()<=16 && history.length()<=8 &&
            (0 until proposals.length()).map{proposals.getJSONObject(it).getString("id")}.toSet().size==proposals.length())
        repeat(proposals.length()){validateAdaptiveProposal(proposals.getJSONObject(it),workspace,actor,root)}
        if(value.getString("state")=="bound"){
            val observation=value.getJSONObject("observation");val tasks=value.getJSONObject("plan").getJSONArray("tasks")
            require(observation.getString("graph_digest")==value.getString("graph_digest") &&
                observation.getInt("graph_revision")==value.getInt("graph_revision") && adaptationDigest(observation.getString("digest")) &&
                tasks.length() in 2..15 && observation.getJSONArray("nodes").length()==tasks.length())
            val blockers=observation.getJSONArray("activation_blockers")
            repeat(blockers.length()){require(blockers.get(it) is String)}
        }
    }
}

@Composable
fun GraphAdaptation(api:NativeApi,workspace:String,actor:String,root:String,accepted:(JSONObject,String)->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,root){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var clarification by remember(owner){mutableStateOf("")}
    var target by remember(owner){mutableStateOf("")}
    var consent by remember(owner){mutableStateOf<String?>(null)}
    var busy by remember(owner){mutableStateOf(false)}
    var uncertain by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var expanded by remember(owner){mutableStateOf(false)}
    var observed by remember(owner){mutableStateOf(false)}
    var historyShown by remember(owner){mutableStateOf(false)}
    fun eligible(proposal:JSONObject,current:JSONObject):Boolean {
        val observation=current.optJSONObject("observation")?:return false
        return !uncertain && proposal.optString("status")=="review_required" && proposal.optJSONObject("plan")!=null &&
            proposal.getInt("previous_revision")==current.getInt("graph_revision") &&
            proposal.getString("previous_graph_digest")==current.getString("graph_digest") &&
            proposal.getString("observation_digest")==observation.getString("digest") && observation.getJSONArray("activation_blockers").length()==0
    }
    fun send(operation:String,proposal:JSONObject?=null){
        if(busy)return
        val previous=view
        if(operation!="graph_adaptation" && (previous==null || previous.optString("state")!="bound" || uncertain))return
        if(operation=="accept_revision" && (previous==null || proposal==null || consent!=proposal.getString("digest") || !eligible(proposal,previous) ||
            adaptationRows(previous,"proposals").none{it.getString("id")==proposal.getString("id") && it.getString("digest")==proposal.getString("digest")}))return
        if(operation=="reject_revision" && (previous==null || proposal==null ||
            proposal.optJSONObject("neural_replacements")==null || proposal.optString("status")!="review_required" ||
            adaptationRows(previous,"proposals").none{it.getString("id")==proposal.getString("id") && it.getString("digest")==proposal.getString("digest")}))return
        val chosenTarget=target
        val answer=clarification.trim()
        busy=true;consent=null;notice="Reading or updating immutable plan history…"
        activeRequest=scope.launch {
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                suspend fun call(body:JSONObject):JSONObject {
                    val result=JSONObject(api.templateCommand(workspace,actor,"routes",body.put("id",root)))
                    validateAdaptation(result,workspace,actor,root);return result
                }
                val body=JSONObject().put("operation",operation)
                if(operation!="graph_adaptation")body.put("graph_root",root).put("graph_digest",checkNotNull(previous).getString("graph_digest"))
                if(operation=="propose_revision" && chosenTarget=="work_1" && answer.isNotEmpty())
                    body.put("interpretation_clarification",answer)
                if(operation=="propose_revision" && chosenTarget.isNotEmpty())body.put("graph_node",chosenTarget)
                if(operation=="accept_revision" || operation=="reject_revision")body.put("proposal_id",checkNotNull(proposal).getString("id")).put("proposal_digest",proposal.getString("digest")).put("consent",true)
                val result=call(body)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(result.getString("operation")==operation && api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                if(operation=="accept_revision"){
                    val selected=checkNotNull(proposal)
                    require(result.getString("proposal_id")==selected.getString("id") && result.getString("proposal_digest")==selected.getString("digest") &&
                        result.getString("state")=="accepted" && result.get("execution_authorized")==false &&
                        result.getString("previous_graph_digest")==selected.getString("previous_graph_digest") && result.getInt("previous_revision")==selected.getInt("previous_revision") &&
                        result.getString("graph_digest")==selected.getString("new_graph_digest") && result.getInt("graph_revision")==selected.getInt("revision"))
                    val graph=result.getJSONObject("graph");val nodes=graph.getJSONArray("nodes")
                    require(graph.getString("workspace_id")==workspace && graph.getString("actor_id")==actor && graph.getString("id")==root &&
                        graph.getString("state")=="bound" && adaptationDigest(graph.getString("graph_digest")) && nodes.length() in 2..15 &&
                        (0 until nodes.length()).map{nodes.getJSONObject(it).getString("id")}.toSet().size==nodes.length())
                    uncertain=false
                    accepted(graph,"Plan revision "+selected.getInt("revision")+" confirmed from proposal "+selected.getString("id")+". Execution permissions remain separate; current graph state is refreshed.")
                }else if(operation=="reject_revision"){
                    val reviewed=checkNotNull(proposal)
                    require(result.getString("state")=="rejected" && !result.getBoolean("execution_authorized") &&
                        result.getString("proposal_id")==reviewed.getString("id") && result.getString("proposal_digest")==reviewed.getString("digest") &&
                        result.getString("graph_digest")==checkNotNull(previous).getString("graph_digest"))
                    val refreshed=call(JSONObject().put("operation","graph_adaptation"))
                    currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                    require(refreshed.getString("operation")=="graph_adaptation" && api.approvalIdentity()==actor)
                    currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                    view=refreshed;uncertain=false;notice="Neural replacement proposal rejected."
                }else if(operation=="propose_revision"){
                    require(result.getString("graph_digest")==checkNotNull(previous).getString("graph_digest") && result.getInt("graph_revision")==previous.getInt("graph_revision") &&
                        result.getString("state") in setOf("review_required","no_safe_alternative"))
                    if(result.getString("state")=="review_required"){
                        val created=result.getJSONObject("proposal");validateAdaptiveProposal(created,workspace,actor,root)
                        require(created.getString("previous_graph_digest")==previous.getString("graph_digest") && created.getInt("previous_revision")==previous.getInt("graph_revision"))
                    }else require(result.isNull("proposal"))
                    val refreshed=call(JSONObject().put("operation","graph_adaptation"))
                    currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                    require(refreshed.getString("operation")=="graph_adaptation" && api.approvalIdentity()==actor)
                    currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                    view=refreshed;uncertain=false;target=""
                    notice=if(result.getString("state")=="no_safe_alternative")"No safe alternative was found under current evidence, capabilities and resources. Current observations are refreshed." else "Immutable alternative proposal recorded. Review its full changes before accepting the plan."
                }else{view=result;uncertain=false;target="";clarification="";notice="Authoritative observations, proposals and immutable revision history loaded."}
            }catch(error:CancellationException){throw error}
            catch(_:Exception){
                val currentActor=try{api.approvalIdentity()}catch(error:CancellationException){throw error}catch(_:Exception){null}
                if(currentOwner===owner){
                    if(currentActor!=actor)view=null
                    if(operation!="graph_adaptation")uncertain=true
                    notice="Adaptation request is unconfirmed or the graph changed. Read current revision history before another change; no retry was sent."
                }
            }finally{if(currentOwner===owner)busy=false}
        }
    }
    Column(verticalArrangement=Arrangement.spacedBy(8.dp)){
        OutlinedButton({expanded=!expanded},enabled=!busy){Text(if(expanded)"Hide adaptive plan history" else "Adaptive plans, alternatives and immutable history")}
        if(expanded){
            Text("Alternative proposals change plan structure. Acceptance grants no inference, private-context transfer, media processing or external-action permission. New operations retain their independent exact review.")
            Button({send("graph_adaptation")},enabled=!busy){Text("Read current adaptation state")}
            Text(notice)
            view?.let{current->
                Text("State: "+current.getString("state")+" · Graph revision: "+current.getInt("graph_revision"))
                SelectionContainer { Text("Objective: "+root+" · Graph: "+current.getString("graph_digest")) }
                current.optJSONObject("observation")?.let{observation->
                    SelectionContainer { Text("Observation: "+observation.getString("digest")) }
                    Text("Current activation blockers",style=MaterialTheme.typography.titleSmall)
                    val blockers=observation.getJSONArray("activation_blockers")
                    if(blockers.length()==0)Text("No activation blocker was reported in this snapshot. Acceptance rechecks current state.")
                    repeat(blockers.length()){Text(blockers.getString(it).replace('_',' '))}
                    OutlinedButton({observed=!observed}){Text("Observed dependencies, attempts, capabilities and budgets")}
                    if(observed)SelectionContainer { Text(observation.toString(2)) }
                }
                Text("Alternative target",style=MaterialTheme.typography.titleSmall)
                Row { RadioButton(target.isEmpty(),{target="";clarification="";consent=null},enabled=!busy && !uncertain);Text("Evaluate complete current graph") }
                val tasks=current.optJSONObject("plan")?.optJSONArray("tasks")?:JSONArray()
                val finalId=if(tasks.length()>0)tasks.getJSONObject(tasks.length()-1).getString("id") else "finish"
                repeat(tasks.length()){index->val node=tasks.getJSONObject(index)
                    val nodeId=node.getString("id")
                    Row { RadioButton(target==nodeId,{target=nodeId;clarification="";consent=null},enabled=!busy && !uncertain);Text(nodeId+" · "+(if(nodeId==finalId)"Final synthesis" else node.getString("action"))) }
                }
                if(target=="work_1" && current.getInt("graph_revision")==1)
                    OutlinedTextField(clarification,{if(it.length<=180)clarification=it},enabled=!busy && !uncertain,
                        label={Text("Pending interpretation answer (optional)")})
                Button({send("propose_revision")},enabled=!busy && !uncertain && current.getString("state")=="bound" && current.getInt("graph_revision")<8){Text("Propose an alternative or continue a limited final")}
                val proposals=adaptationRows(current,"proposals")
                if(proposals.isEmpty())Text("No retained alternative proposals.")
                proposals.forEach{proposal->
                    Text("Revision "+proposal.getInt("revision")+" · "+proposal.getString("reason").replace('_',' ')+" · "+proposal.getString("status").replace('_',' '),style=MaterialTheme.typography.titleMedium)
                    SelectionContainer { Text("Proposal: "+proposal.getString("id")+" · Created: "+proposal.getString("created_at")+" · Expires: "+proposal.getString("expires_at")) }
                    SelectionContainer { Text("Previous graph: "+proposal.getString("previous_graph_digest")+" · Proposed graph: "+proposal.getString("new_graph_digest")+" · Proposal digest: "+proposal.getString("digest")) }
                    listOf("continuation","proposing_agent","changed_nodes","added_nodes","removed_nodes","dependencies","capability_requirements","replacement_attempts","neural_replacements","alternatives","released_evidence","authorization_state","partial_result").forEach{key->
                        if(!proposal.isNull(key))SelectionContainer { Text(key.replace('_',' ')+": "+proposal.get(key).toString()) }
                    }
                    if(!proposal.isNull("plan"))SelectionContainer { Text("Complete proposed plan: "+proposal.getJSONObject("plan").toString(2)) }
                    else Text("The private plan payload was erased. Its immutable identity remains in history.")
                    val allowed=!busy && eligible(proposal,current)
                    Row { Checkbox(consent==proposal.getString("digest"),{consent=if(it)proposal.getString("digest") else null},enabled=allowed);Text("Accept this exact plan revision, graph digest and immutable attempt replacements. Execution permissions remain separate") }
                    if(proposal.optJSONObject("neural_replacements")!=null && proposal.optString("status")=="review_required"){
                        Button({send("reject_revision",proposal)},enabled=!busy && !uncertain){Text("Reject neural replacement")}
                    }
                    Button({send("accept_revision",proposal)},enabled=allowed && consent==proposal.getString("digest")){Text("Confirm this exact plan revision")}
                }
                OutlinedButton({historyShown=!historyShown}){Text("Immutable accepted revision history")}
                if(historyShown)adaptationRows(current,"history").forEach{SelectionContainer { Text(it.toString(2)) }}
            }
        }
    }
}

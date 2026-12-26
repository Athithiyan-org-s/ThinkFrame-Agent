package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.UUID

private data class InstallationReview(val command:JSONObject,val entry:JSONObject,val actor:String,val action:String,val offset:Int,val query:String,val compatibility:JSONObject?=null)
private fun installationRequirements(entry:JSONObject):String{
    val content=entry.optJSONObject("publication")?.optJSONObject("content")?:return "Publication unavailable. Existing installation records remain authoritative."
    val nodes=content.optJSONArray("plan")
    if(nodes!=null)return (0 until nodes.length()).joinToString("\n\n"){index->
        val node=nodes.getJSONObject(index)
        val source=if(node.isNull("from_node"))node.optString("input","") else "Result of "+node.getString("from_node")
        val condition=node.optJSONObject("when")?.let{rule->rule.getString("node")+"."+rule.getString("field")+
            if(rule.isNull("matches"))" must be present" else " equals "+rule.get("matches").toString()}?:"No condition"
        node.getString("id")+" · "+node.getString("tool")+"\nInput: "+source+"\nCondition: "+condition
    }
    return "Objective: "+content.optString("objective","")+"\nRequested output ceiling "+content.optInt("max_output")+
        " tokens. A registered local model and independent execution authorization remain required.\nDeclared policy: "+(content.optJSONObject("policy")?.toString(2)?:"Current backend planning policy")
}

@Composable
fun Installations(api:NativeApi,workspace:String,kind:String){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,kind){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var query by remember(owner){mutableStateOf("")}
    var action by remember(owner){mutableStateOf("catalog")}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var confirm by remember(owner){mutableStateOf<InstallationReview?>(null)}
    var offset by remember(owner){mutableStateOf(0)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var expanded by remember(owner){mutableStateOf(false)}
    var show by remember(owner){mutableStateOf(-1)}
    var history by remember(owner){mutableStateOf(false)}
    fun request(mode:String,start:Int=0,review:InstallationReview?=null){
        if(busy)return
        busy=true;show=-1
        activeRequest=scope.launch{
            try{
                val user=api.approvalIdentity()
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","installations").put("kind",kind).put("query",review?.query?:query)
                    .put("action",mode).put("offset",start)
                if(review!=null){
                    require(review.actor==user && view?.getString("actor_id")==user)
                    body.put("change",JSONObject(review.command.toString()).put("consent",true))
                }
                val data=JSONObject(api.templateCommand(workspace,user,"library",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==user)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(data.getString("workspace_id")==workspace && data.getString("actor_id")==user &&
                    data.getString("kind")==kind && data.get("review_before_install")==true && data.get("execution_authorized")==false &&
                    data.getJSONArray("entries").length()<=10 && data.getJSONArray("history").length()<=50)
                val entries=data.getJSONArray("entries")
                repeat(entries.length()){require(entries.getJSONObject(it).get("grants_inherited")==false)}
                if(review!=null){
                    val cmd=review.command;val receipt=data.getJSONObject("receipt")
                    require(data.getString("command_id")==cmd.getString("id") && data.get("reused") is Boolean &&
                        receipt.getString("id")==cmd.getString("id") && receipt.getString("action")==cmd.getString("operation") &&
                        listOf("copy_id","publisher","source_id","fingerprint").all{receipt.getString(it)==cmd.getString(it)} &&
                        receipt.getInt("source_revision")==cmd.getInt("source_revision") &&
                        receipt.opt("review_digest").let{it==cmd.opt("review_digest") || (it==JSONObject.NULL && !cmd.has("review_digest"))} &&
                        receipt.getInt("copy_revision")==cmd.getInt("copy_revision")+(if(cmd.getString("operation") in listOf("install","upgrade"))1 else 0))
                }
                view=data;offset=start;action=mode
                notice=if(review!=null)"Exact command confirmed in durable installation history. Current catalog refreshed; copies remain inert." else "Workspace results"
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){view=null;notice="Listing or decision unconfirmed. Refresh installations and history before another decision; no retry was sent."}}
            finally{if(currentOwner===owner){busy=false;activeRequest=null}}
        }
    }
    fun prepare(entry:JSONObject,offer:JSONObject,result:JSONObject){
        if(busy)return
        val frozen=JSONObject(offer.toString()).put("id",UUID.randomUUID().toString())
        if(!frozen.has("copy_id"))frozen.put("copy_id",UUID.randomUUID().toString())
        val pending=InstallationReview(frozen,JSONObject(entry.toString()),result.getString("actor_id"),action,offset,query)
        if(frozen.getString("operation") !in listOf("install","upgrade")){confirm=pending;return}
        busy=true;confirm=null
        activeRequest=scope.launch{
            try{
                val user=api.approvalIdentity()
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(user==pending.actor)
                val body=JSONObject().put("operation","template_review").put("kind",kind).put("action",frozen.getString("operation"))
                listOf("copy_id","copy_revision","publisher","source_id","source_revision","fingerprint").forEach{body.put(it,frozen.get(it))}
                val result=JSONObject(api.templateCommand(workspace,user,"library",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==user)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val manifest=result.getJSONObject("manifest");val policy=result.getJSONObject("policy")
                require(result.getString("schema")=="thinkframe.template-review.v1" && result.getString("workspace_id")==workspace &&
                    result.getString("actor_id")==user && result.getString("kind")==kind && result.getString("action")==frozen.getString("operation") &&
                    listOf("copy_id","copy_revision","publisher","source_id","source_revision","fingerprint").all{result.get(it)==frozen.get(it)} &&
                    result.get("execution_authorized")==false && result.get("grants_inherited")==false &&
                    result.getString("review_digest").matches(Regex("[a-f0-9]{64}")) && manifest.getString("kind")==kind &&
                    manifest.get("supported")==true && manifest.get("execution_authorized")==false && policy.get("installation_copies_data_only")==true)
                frozen.put("review_digest",result.getString("review_digest"));confirm=pending.copy(command=frozen,compatibility=result)
                notice="Exact source, copy and listing review received. Read it before confirming."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){confirm=null;notice="Exact review unavailable. Refresh the catalog before another decision."}}
            finally{if(currentOwner===owner){busy=false;activeRequest=null}}
        }
    }
    TextButton({expanded=!expanded},enabled=!busy){Text("Search and manage installations")}
    if(expanded)Column{
        Text("No credentials, private source access or execution grants transfer. Detach preserves local versions. Uninstall removes unchanged copies. Installation requires an exact compatibility review; current worker readiness and authorization remain separate.")
        OutlinedTextField(query,{if(it.length<=80){query=it;view=null;show=-1;confirm=null}},enabled=!busy,label={Text("Title, project or copy ID")})
        TextButton({request("catalog")},enabled=!busy){Text("Search published templates")}
        TextButton({request("installed")},enabled=!busy){Text("My installations")}
        Text(notice)
        view?.let{ result->
            val rows=result.getJSONArray("entries")
            if(rows.length()==0)Text("No matches")
            repeat(rows.length()){i->
                val row=rows.getJSONObject(i)
                val title=row.optJSONObject("publication")?.optString("title") ?: row.optJSONObject("installation")?.optString("copy_id") ?: "Template"
                TextButton({show=if(show==i)-1 else i},enabled=!busy){Text(title+" · "+row.getString("compatibility"))}
                if(show==i){
                    Text("Declared dependencies and inputs")
                    SelectionContainer{Text(installationRequirements(row))}
                    SelectionContainer{Text(row.toString(2))}
                    val actions=row.getJSONArray("actions")
                    repeat(actions.length()){j->
                        val offer=actions.getJSONObject(j)
                        Button({prepare(row,offer,result)},enabled=!busy&&!row.getBoolean("grants_inherited")){
                            Text(offer.getString("operation")+" v"+offer.getInt("source_revision"))
                        }
                    }
                }
            }
            if(offset>0)TextButton({request(action,offset-10)},enabled=!busy){Text("Previous")}
            if(rows.length()==10&&offset<30000)TextButton({request(action,offset+10)},enabled=!busy){Text("Next")}
            TextButton({history=!history}){Text("Most recent 50 installation decisions")}
            if(history)SelectionContainer{Text(result.getJSONArray("history").toString(2))}
        }
        confirm?.let{ review->
            SelectionContainer{Text("Exact decision for actor "+review.actor+" in workspace "+workspace+"\n"+review.command.toString(2))}
            AlertDialog(onDismissRequest={confirm=null},title={Text("Confirm "+review.command.getString("operation"))},
                text={Column(Modifier.verticalScroll(rememberScrollState())){
                    Text("Approve the displayed publisher, source fingerprint, copy identity and revision? No execution authority transfers. Uninstall removes an unchanged copy; detach retains its local versions.")
                    SelectionContainer{Text(review.command.toString(2))}
                    review.compatibility?.let{Text("Exact compatibility and dependency review. Installation copies data only. Measured prompts, worker readiness and invocation permissions are separate.")
                        if(it.getJSONObject("manifest").isNull("declared_support_ceiling"))Text("No specialist support ceiling is declared. Runtime execution requires a separate resource review.")
                        SelectionContainer{Text(it.toString(2))}}
                }},
                confirmButton={TextButton({confirm=null;request(review.action,review.offset,review)},enabled=!busy){Text("Confirm")}},
                dismissButton={TextButton({confirm=null}){Text("Cancel")}})
        }
    }
}

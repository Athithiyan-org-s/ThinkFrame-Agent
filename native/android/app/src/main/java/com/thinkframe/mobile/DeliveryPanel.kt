package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

internal val externalActionPaths=mapOf("create_work_item_v1" to "/thinkframe/work-items",
    "publish_review_notice_v1" to "/thinkframe/review-notices")
internal fun deliveryPath(effect:String?):String=if(effect==null)"/thinkframe/artifacts" else requireNotNull(externalActionPaths[effect])

private data class Delivery(val id:String,val host:String,val author:String,val reviewer:String?,
                            val artifact:String,val revision:Int,val digest:String,val state:String,val expires:String,
                            val objective:String?,val agent:String?,val binding:String?,val receiptOutcome:String?,val receiptObserved:String?,val effect:String?)
private data class Inbox(val admin:Boolean,val entries:List<Delivery>,val payload:String?)

private fun decodeInbox(response:JSONObject,workspace:String,actor:String,target:Delivery?,review:Boolean):Inbox{
    require(response.getString("workspace_id")==workspace && response.getString("actor_id")==actor)
    val admin=response.getBoolean("admin")
    val rows=response.getJSONArray("entries")
    require(rows.length()<=50)
    val entries=List(rows.length()){i->
        val item=rows.getJSONObject(i)
        fun uuid(name:String)=UUID.fromString(item.getString(name)).toString()
        val author=uuid("author")
        val host=item.getString("host")
        val digest=item.getString("digest")
        require(uuid("workspace_id")==workspace && (author==actor||admin) &&
            host.matches(Regex("[a-z0-9.-]{1,253}")) && digest.matches(Regex("[0-9a-f]{64}")))
        fun optional(name:String)=if(item.isNull(name))null else item.getString(name)
        val objective=optional("objective_id")?.let{UUID.fromString(it).toString()}
        val agent=optional("agent_id");val binding=optional("binding_digest")
        val effect=optional("external_action")
        require(effect==null||(effect in externalActionPaths && objective!=null))
        require((objective==null)==(agent==null) && (objective==null)==(binding==null) &&
            (agent==null||agent.matches(Regex("[a-z][a-z0-9_-]{0,23}"))) && (binding==null||binding.matches(Regex("[0-9a-f]{64}"))))
        Delivery(uuid("id"),host,author,if(item.isNull("reviewer")) null else uuid("reviewer"),
            uuid("artifact"),item.getInt("revision"),digest,item.getString("state"),item.getString("expires_at"),
            objective,agent,binding,optional("receipt_outcome"),optional("receipt_observed_at"),effect)
    }
    require(entries.distinctBy{it.id}.size==entries.size)
    if(target!=null){
        val row=entries.single()
        require(row.id==target.id && row.host==target.host && row.digest==target.digest &&
            row.author==target.author && row.revision==target.revision && row.artifact==target.artifact &&
            row.objective==target.objective && row.agent==target.agent && row.binding==target.binding && row.effect==target.effect)
    }
    val payload=if(review)response.getString("body") else null
    if(payload!=null){
        val bytes=payload.toByteArray()
        require(bytes.size<=128000 && MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString(""){"%02x".format(it)}==target?.digest)
    }
    return Inbox(admin,entries,payload)
}

@Composable
fun DeliveryPanel(api:NativeApi,workspace:String,actor:String){
    val scope=rememberCoroutineScope()
    var busy by remember{mutableStateOf(false)}
    var inbox by remember{mutableStateOf<Inbox?>(null)}
    var decision by remember{mutableStateOf<String?>(null)}
    var notice by remember{mutableStateOf("")}
    fun load(action:String,entry:Delivery?=null){
        if(busy)return
        busy=true;inbox=null;notice=""
        scope.launch {
            try{
                val command=JSONObject().put("operation","delivery").put("action",action)
                if(entry!=null){
                    command.put("id",entry.id)
                    if(action!="review"){
                        command.put("digest",entry.digest).put("host",entry.host).put("consent",true)
                        entry.binding?.let{command.put("binding_digest",it)}
                        entry.effect?.let{command.put("external_action",it)}
                    }
                }
                val result=api.artifactRequest(workspace,actor,command)
                inbox=decodeInbox(result,workspace,actor,entry,action=="review")
                if(inbox?.entries?.isEmpty()==true)notice="No requests."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Inbox unavailable or action unconfirmed. Refresh before acting."}
            finally{busy=false}
        }
    }
    Column {
        Text("External artifact deliveries",style=MaterialTheme.typography.titleLarge)
        OutlinedButton({load("list")},enabled=!busy){Text("Refresh delivery inbox")}
        if(busy)LinearProgressIndicator()
        if(notice.isNotEmpty())Text(notice)
        inbox?.let { view ->
            view.entries.forEach { row ->
                Text((row.effect?:"Artifact delivery")+" · "+row.state)
                Text("https://"+row.host+deliveryPath(row.effect))
                Text("Version "+row.revision+" of "+row.artifact+" by "+row.author)
                row.objective?.let{Text("Objective "+it+" · task "+row.agent)}
                row.binding?.let{Text("Action binding "+it)}
                if(row.receiptOutcome!=null)Text("Authenticated receiver receipt: "+row.receiptOutcome+" · "+row.receiptObserved+". No replay authorized.")
                else if(row.state=="unknown")Text("Receipt uncertain. No automatic retry.")
                if(row.state in setOf("pending","approved","queued")){
                    Text("Expires "+row.expires)
                    if(view.payload==null){
                        TextButton({load("review",row)}){Text("Inspect payload")}
                    }else{
                        SelectionContainer{Text(view.payload)}
                        Text("SHA-256 "+row.digest)
                        if(view.admin && row.author!=actor && row.state=="pending"){
                            Button({decision="approve"}){Text("Approve exact payload")}
                            TextButton({decision="reject"}){Text("Reject")}
                        }
                        if(row.author==actor && row.state=="approved" && row.reviewer!=null && row.reviewer!=actor)
                            Button({decision="queue"}){Text("Authorize external delivery")}
                        TextButton({decision="revoke"}){Text("Revoke")}
                        decision?.let { action ->
                            AlertDialog(onDismissRequest={decision=null},title={Text("Confirm delivery action")},
                                text={Text((if(action=="queue")"Sending may be irreversible. Send this JSON to "
                                    else "Apply to the exact payload for ")+"https://"+row.host+deliveryPath(row.effect)+"?")},
                                confirmButton={TextButton({decision=null;load(action,row)}){
                                    Text(if(action=="queue")"Send externally" else action)
                                }},
                                dismissButton={TextButton({decision=null}){Text("Cancel")}})
                        }
                    }
                }
            }
        }
    }
}

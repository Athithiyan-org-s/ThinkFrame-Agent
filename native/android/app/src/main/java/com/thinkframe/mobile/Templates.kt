package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private data class TemplateAction(val text:String,val apply:()->Unit)

@Composable
fun Templates(api:NativeApi,workspace:String,back:()->Unit){
    var kind by remember(workspace){mutableStateOf("agent")}
    Column{
        Row{
            TextButton(back){Text("Back")}
            listOf("agent","workflow","schedules").forEach{ option->
                TextButton({kind=option},enabled=kind!=option){Text(option)}
            }
        }
        key(workspace,kind){
            if(kind=="schedules")Schedules(api,workspace) else TemplateLibrary(api,workspace,kind)
        }
    }
}

private fun records(raw:String,max:Int):List<JSONObject>{
    val list=JSONArray(raw)
    require(list.length()<=max)
    return List(list.length()){list.getJSONObject(it)}
}

@Composable
private fun TemplateLibrary(api:NativeApi,workspace:String,kind:String){
    val scope=rememberCoroutineScope()
    var rows by remember{mutableStateOf(emptyList<JSONObject>())}
    var runs by remember{mutableStateOf(emptyList<JSONObject>())}
    var tab by remember{mutableStateOf("browse")}
    var offset by remember{mutableStateOf(0)}
    var history by remember{mutableStateOf<String?>(null)}
    var actor by remember{mutableStateOf<String?>(null)}
    var busy by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    var title by remember{mutableStateOf("")}
    var project by remember{mutableStateOf("")}
    var draft by remember{mutableStateOf("")}
    var firstQuery by remember{mutableStateOf("")}
    var fallbackQuery by remember{mutableStateOf("")}
    var base by remember{mutableStateOf<JSONObject?>(null)}
    var scheduled by remember{mutableStateOf<JSONObject?>(null)}
    var confirmation by remember{mutableStateOf<TemplateAction?>(null)}
    val valid=!busy&&title.isNotBlank()&&project.isNotBlank()&&draft.toByteArray().size in 1..65536

    fun request(action:String,row:JSONObject?=null,start:Int=0){
        if(busy)return
        busy=true;notice="";rows=emptyList()
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user)
                actor=user
                val cmd=JSONObject().put("operation",action).put("kind",kind)
                val listing=action in setOf("browse","market","history")
                val target=row?.getString("id")?:if(action=="history")history else null
                if(listing)cmd.put("offset",start) else cmd.put("revision",row?.getInt("revision")?:0)
                if(action=="save")cmd.put("content",JSONObject(draft)).put("title",title).put("project",project)
                    .put("id",target?:UUID.randomUUID().toString())
                else if(target!=null)cmd.put("id",target)
                val results=records(api.templateCommand(workspace,user,"library",cmd),30)
                results.forEach{ r->
                    require(r.getString("workspace_id")==workspace && r.getString("kind")==kind &&
                        (if(action=="market")r.getBoolean("published") else r.getString("actor_id")==user) &&
                        r.getInt("revision") in 1..100 && (target==null||r.getString("id")==target))
                    UUID.fromString(r.getString("id"));UUID.fromString(r.getString("actor_id"))
                    r.getString("title");r.getString("project");r.getBoolean("published")
                    r.getJSONObject("content").get(if(kind=="agent")"objective" else "plan")
                }
                if(listing){
                    rows=results;offset=start;tab=action;history=target
                    if(rows.isEmpty())notice="No items on this page."
                }else{
                    if(action=="save"){
                        val saved=results.single()
                        require(saved.getString("id")==cmd.getString("id")&&saved.getInt("revision")==cmd.getInt("revision")+1)
                        base=saved;draft=saved.getJSONObject("content").toString(2)
                    }
                    if(action=="delete"&&base?.getString("id")==target)base=null
                    offset=0;notice="Library updated. Browse to see changes."
                }
            }catch(e:CancellationException){throw e} catch(_:Exception){notice="Unconfirmed. Check JSON, access and latest revision. Publishing requires an administrator."}
            finally{busy=false}
        }
    }

    fun job(action:String,row:JSONObject?=null,id:String=UUID.randomUUID().toString()){
        if(busy)return
        busy=true;notice="";runs=emptyList()
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user)
                actor=user
                val cmd=JSONObject().put("operation",action)
                if(action!="list")cmd.put("id",id)
                if(row!=null){
                    require(row.getString("actor_id")==user)
                    val value=row.getJSONObject("content")
                    if(kind=="agent"){
                        cmd.put("mode","team").put("prompt",value.getString("objective")).put("max_output",value.getInt("max_output"))
                        value.optJSONObject("policy")?.let{cmd.put("policy",it)}
                    }else cmd.put("plan",value.getJSONArray("plan"))
                }
                val raw=api.templateCommand(workspace,user,kind,cmd)
                if(action=="cancel"){
                    notice=JSONObject(raw).getString("status")+". Refresh for current state."
                    return@launch
                }
                if(action=="progress"){
                    val activity=JSONObject(raw)
                    val nodes=activity.getJSONArray("nodes")
                    require(activity.getString("workspace_id")==workspace && activity.getString("actor_id")==user &&
                        activity.getString("id")==id && nodes.length() in 1..8)
                    notice="Attempt "+activity.getInt("attempt")+" · "+activity.getString("state")+"\n"+
                        List(nodes.length()){i->
                            val node=nodes.getJSONObject(i)
                            node.getString("id")+" · "+node.getString("tool")+" · "+node.getString("state")
                        }.joinToString("\n")
                    return@launch
                }
                val result=if(action=="list")records(raw,10) else listOf(JSONObject(raw))
                result.forEach{r->
                    val identity=UUID.fromString(r.getString("id")).toString()
                    require(r.getString("workspace_id")==workspace && r.getString("actor_id")==user &&
                        r.getString("resource_id")==identity && (action=="list"||identity==id) &&
                        r.getString("kind")== (if(kind=="agent")"local_chat" else "workflow_run"))
                    r.getString("state")
                }
                if(kind=="agent")notice="Open local activity for "+id
                else {
                    runs=result
                    if(action=="read")notice=result.single().optJSONObject("result")?.toString(2)?:"Result unavailable."
                }
            }catch(e:CancellationException){throw e} catch(_:Exception){notice="Request unconfirmed. Refresh history before retrying. "+id}
            finally{busy=false}
        }
    }

    scheduled?.let { version ->
        TextButton({scheduled=null}){Text("Return to workflow versions")}
        key(version.getString("id"),version.getInt("revision")) {
            Schedules(api,workspace,version)
        }
        return
    }
    confirmation?.let{ change ->
        AlertDialog(onDismissRequest={confirmation=null},title={Text("Confirm template action")},text={Text(change.text)},
            confirmButton={TextButton({confirmation=null;change.apply()},enabled=!busy){Text("Confirm")}},
            dismissButton={TextButton({confirmation=null}){Text("Cancel")}})
    }
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{Installations(api,workspace,kind)}
        item{MarketplaceGovernance(api,workspace,kind)}
        item{
            Row{
                TextButton({request("browse")},enabled=!busy){Text("My versions")}
                TextButton({request("market")},enabled=!busy){Text("Marketplace")}
            }
            if(busy)LinearProgressIndicator()
            if(notice.isNotBlank())SelectionContainer{Text(notice)}
            Text("Private editor",style=MaterialTheme.typography.titleMedium)
            OutlinedTextField(project,{if(it.length<=80)project=it},label={Text("Project")},enabled=!busy)
            OutlinedTextField(title,{if(it.length<=100)title=it},label={Text("Title")},enabled=!busy)
            Text(if(kind=="agent")"Include objective and max_output (1–512). Optional policy limits roles, parallelism and support tokens."
                else "Provide a plan of up to eight ordered tool nodes. Review every input and condition.")
            OutlinedTextField(draft,{draft=it},label={Text("Template JSON")},minLines=4,maxLines=16,enabled=!busy)
            if(kind=="workflow"){
                Text("Search workspace documents. The second query runs only when the first finds no matches. Start with empty template JSON.")
                OutlinedTextField(firstQuery,{firstQuery=it},label={Text("First knowledge query")},enabled=!busy)
                OutlinedTextField(fallbackQuery,{fallbackQuery=it},label={Text("Fallback knowledge query")},enabled=!busy)
                Button({
                    val plan=JSONArray()
                    for(query in listOf(firstQuery,fallbackQuery)){
                        val input=JSONObject().put("query",query).toString()
                        if(query.isBlank() || query.codePointCount(0,query.length)>256 || input.toByteArray().size>512){
                            notice="Enter two queries of 1–256 characters and at most 512 encoded bytes each."
                            return@Button
                        }
                        val node=JSONObject().put("id",if(plan.length()==0)"search" else "fallback")
                            .put("tool","knowledge_search").put("input",input)
                        if(plan.length()>0)node.put("when",JSONObject().put("node","search").put("field","count").put("matches",0))
                        plan.put(node)
                    }
                    base=null
                    draft=JSONObject().put("plan",plan).toString(2)
                    notice="Review both queries. Nothing has been saved or run."
                },enabled=!busy&&draft.isEmpty()){Text("Prepare search draft")}
            }
            Button({request("save")},enabled=valid){Text("Save private copy")}
            base?.let{ version ->
                TextButton({request("save",version)},enabled=valid&&version.getInt("revision")<100){
                    Text("Revise "+version.getString("title")+" v"+version.getInt("revision"))
                }
            }
            Text(if(tab=="market")"Published to workspace" else "My templates",style=MaterialTheme.typography.titleMedium)
        }
        items(rows){ row ->
            Text(row.getString("project")+" / "+row.getString("title")+" · v"+row.getInt("revision"))
            Text(row.getString("actor_id"))
            SelectionContainer{Text(row.getJSONObject("content").toString(2))}
            TextButton({
                confirmation=TemplateAction("Replace the editor draft? Save a private copy separately."){
                    title=row.getString("title");project=row.getString("project");draft=row.getJSONObject("content").toString(2)
                    base=if(tab=="market")null else row
                }
            },enabled=!busy){Text(if(tab=="market")"Copy into editor" else "Open in editor")}
            if(tab!="market"){
                if(kind=="workflow")TextButton({scheduled=row},enabled=!busy){Text("Schedule this version")}
                TextButton({request("history",row)},enabled=!busy){Text("Show history")}
                TextButton({confirmation=TemplateAction("Queue this version locally? The job uses workspace capacity and retains its inputs."){
                    job("submit",row)
                }},enabled=!busy){Text("Run saved version")}
                if(tab=="browse"){
                    Text("Review publication, private sharing and withdrawal in the governance controls above.")
                    TextButton({confirmation=TemplateAction("Delete this template and its history?"){request("delete",row)}},
                        enabled=!busy){Text("Delete all versions")}
                }
            }
        }
        item{
            if(offset>0)TextButton({request(tab,start=offset-30)},enabled=!busy){Text("Previous")}
            if(rows.size==30)TextButton({request(tab,start=offset+30)},enabled=!busy){Text("Next")}
            if(kind=="workflow")Button({job("list")},enabled=!busy){Text("Refresh recent workflow jobs")}
        }
        items(runs){ run ->
            val id=run.getString("id")
            Text(id+" · "+run.getString("state"))
            TextButton({job("progress",id=id)},enabled=!busy){Text("Node activity")}
            TextButton({job("read",id=id)},enabled=!busy){Text("Read results")}
            if(run.getString("state") in setOf("queued","running")){
                TextButton({job("cancel",id=id)},enabled=!busy){Text("Request cancellation")}
            }
        }
    }
}

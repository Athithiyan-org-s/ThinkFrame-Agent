package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

@Composable
fun Schedules(api:NativeApi,workspace:String,version:JSONObject?=null){
    var submitted by remember{mutableStateOf(false)}
    val scope=rememberCoroutineScope()
    var draft by remember{mutableStateOf("")}
    var items by remember{mutableStateOf(emptyList<JSONObject>())}
    var actor by remember{mutableStateOf<String?>(null)}
    var busy by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    var history by remember{mutableStateOf<JSONObject?>(null)}
    var decision by remember{mutableStateOf<JSONObject?>(null)}

    fun load(row:JSONObject,before:String?=null){
        val user=actor?:return
        if(busy)return
        busy=true;history=null;notice=""
        scope.launch{
            try{
                val id=row.getString("id")
                val cmd=JSONObject().put("operation","history").put("id",id).put("before",before)
                val page=JSONObject(api.templateCommand(workspace,user,"schedules",cmd))
                val events=page.getJSONArray("events")
                require(page.getString("actor_id")==user && page.getString("workspace_id")==workspace &&
                    page.getString("id")==id && (if(page.isNull("before"))null else page.getString("before"))==before &&
                    events.length()<=10 && (!page.getBoolean("more")||events.length()==10))
                val seen=mutableSetOf<String>()
                repeat(events.length()){index->
                    val event=events.getJSONObject(index)
                    val job=UUID.fromString(event.getString("job_id")).toString()
                    event.getString("created_at")
                    val steps=event.getJSONArray("steps")
                    require(job!=before&&seen.add(job)&&steps.length() in 1..8&&steps.getJSONObject(0).getString("job_id")==job)
                    repeat(steps.length()){position->
                        val step=steps.getJSONObject(position)
                        step.getString("kind");step.getString("outcome");step.getInt("ordinal");step.getBoolean("cancel_requested")
                        if(!step.isNull("job_id"))UUID.fromString(step.getString("job_id"))
                    }
                }
                history=page
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Run history unavailable. Reload the latest page."}
            finally{busy=false}
        }
    }

    fun send(body:JSONObject){
        if(busy)return
        busy=true;items=emptyList();notice="";history=null
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user)
                if(version!=null){
                    require(version.getString("actor_id")==user && version.getString("workspace_id")==workspace)
                    if(body.getString("operation")=="create")submitted=true
                }
                actor=user
                val raw=api.templateCommand(workspace,user,"schedules",body)
                val action=body.getString("operation")
                val rows=if(action=="list"){
                    val list=JSONArray(raw)
                    require(list.length()<=20)
                    List(list.length()){list.getJSONObject(it)}
                }else listOf(JSONObject(raw))
                rows.forEach{row->
                    require(row.getString("workspace_id")==workspace&&row.getString("actor_id")==user)
                    val id=UUID.fromString(row.getString("id")).toString()
                    if(action=="trigger"){
                        require(row.getString("kind")=="workflow_run"&&row.getString("resource_id")==id)
                        notice="Workflow job "+id
                        return@launch
                    }
                    require(action=="list"||body.getString("id")==id)
                    row.getString("title");row.getString("state");row.getString("trigger_kind")
                    require(row.getInt("revision")>0)
                }
                items=rows
                if(action=="create")draft=""
                if(rows.isEmpty())notice="No schedules."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Unconfirmed. Refresh schedules and jobs before retrying. "+body.optString("id")}
            finally{busy=false}
        }
    }

    fun change(row:JSONObject,action:String){
        val values=JSONObject().put("operation",action).put("id",row.getString("id"))
        if(action=="trigger")values.put("event_id",UUID.randomUUID().toString())
        else values.put("revision",row.getInt("revision"))
        if(action=="halt")values.put("consent",true)
        decision=values
    }

    fun review(draft:String){
                try{
                    val cmd=JSONObject(draft)
                    val allowed=setOf("title","plan","trigger_kind","interval_minutes","max_runs","objective_node","objective","branches","answer_tool")
                    require(cmd.keys().asSequence().all{it in allowed}&&cmd.has("plan"))
                    decision=cmd.put("id",UUID.randomUUID().toString()).put("operation","create").put("consent",true)
                        .put("objective_consent",cmd.has("objective"))
                }catch(_:Exception){notice="Use a definition without identity, consent or receipt fields."}
    }

    decision?.let{ cmd ->
        AlertDialog(onDismissRequest={decision=null},title={Text(if(cmd.optBoolean("objective_consent"))
            "Authorize recurring tools and local objectives" else "Confirm schedule action")},
            text={Column(Modifier.verticalScroll(rememberScrollState())){
                if(cmd.optString("operation")=="halt")Text("Stop every run permanently and request cancellation of outstanding jobs. Completed results remain.")
                else Text("Queued jobs remain. Each objective consumes capacity. Copies may remain after source removal.")
                SelectionContainer{Text(cmd.toString(2))}
            }},confirmButton={TextButton({decision=null;send(cmd)},enabled=!busy){Text("Confirm")}},
            dismissButton={TextButton({decision=null}){Text("Cancel")}})
    }
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{
            Text("Local workflow schedules",style=MaterialTheme.typography.titleMedium)
            if(version!=null){
                if(submitted)Text("Check schedules below for this version before creating another schedule.")
                else ScheduleEditor(version,!busy){review(it)}
            }else{
            Text("Paste a JSON object with title, plan, trigger_kind (interval or webhook), max_runs (1–100) and interval_minutes (15–1440 for intervals). Optional objective_node and objective authorize local inference. Branches may copy earlier outputs. A branch with a local objective parent can set when to complete or partial. Schedules expire after seven days.")
            OutlinedTextField(draft,{draft=it},minLines=5,maxLines=20,enabled=!busy,label={Text("Schedule JSON")})
            Button({
                review(draft)
            },enabled=!busy&&draft.toByteArray().size in 1..48000){Text("Review recurring authorization")}
            }
            OutlinedButton({send(JSONObject().put("operation","list"))},enabled=!busy){Text("Refresh schedules")}
            if(busy)LinearProgressIndicator()
            if(notice.isNotEmpty())SelectionContainer{Text(notice)}
        }
        items(items){ row ->
            val state=row.getString("state")
            Text(row.getString("title")+" · "+state)
            SelectionContainer{Text(row.toString(2))}
            TextButton({load(row)},enabled=!busy){Text("Show latest runs")}
            history?.takeIf{it.getString("id")==row.getString("id")}?.let{ page->
                val events=page.getJSONArray("events")
                if(events.length()==0)Text("No retained runs.")
                repeat(events.length()){index->
                    val event=events.getJSONObject(index)
                    Text(event.getString("created_at"),style=MaterialTheme.typography.titleSmall)
                    val steps=event.getJSONArray("steps")
                    repeat(steps.length()){position->
                        val step=steps.getJSONObject(position)
                        val name=if(step.getString("kind")=="branch")"Branch "+(step.getInt("ordinal")-1) else step.getString("kind")
                        val status=if(step.isNull("state"))step.getString("outcome") else step.optString("state")
                        Text(name+" · "+status+(if(step.getBoolean("cancel_requested"))" · cancellation requested" else ""))
                        if(!step.isNull("job_id"))SelectionContainer{Text(step.getString("job_id"))}
                    }
                }
                if(page.getBoolean("more"))TextButton({
                    load(row,events.getJSONObject(events.length()-1).getString("job_id"))
                },enabled=!busy){Text("Older runs")}
            }
            TextButton({change(row,"halt")},enabled=!busy){Text("Stop schedule and outstanding jobs")}
            if(state=="active"||state=="paused"){
                val next=if(state=="active")"pause" else "resume"
                TextButton({change(row,next)},enabled=!busy){Text(next)}
                TextButton({change(row,"revoke")},enabled=!busy){Text("Revoke future runs")}
                if(state=="active"&&row.getString("trigger_kind")=="webhook"){
                    TextButton({change(row,"trigger")},enabled=!busy){Text("Trigger once")}
                }
            }
        }
    }
}

@Composable
private fun ScheduleEditor(version:JSONObject,enabled:Boolean,review:(String)->Unit){
    val plan=version.optJSONObject("content")?.optJSONArray("plan")
    if(plan==null || plan.length() !in 1..8){Text("Invalid plan.");return}
    val nodes=List(plan.length()){i->plan.optJSONObject(i)?.optString("id").orEmpty()}
    if(nodes.any{it.isBlank()}||nodes.toSet().size!=nodes.size){Text("Invalid nodes.");return}
    var title by remember{mutableStateOf(version.getString("title"))}
    var interval by remember{mutableStateOf(true)}
    var minutes by remember{mutableStateOf("60")}
    var runs by remember{mutableStateOf("1")}
    var selected by remember{mutableStateOf("")}
    var goal by remember{mutableStateOf("")}
    var tool by remember{mutableStateOf("")}
    var notice by remember{mutableStateOf("")}
    Text(version.getString("title")+" · v"+version.getInt("revision"))
    Text("A separate copy of this plan expires after seven days. Editing or deleting the template does not stop it.")
    OutlinedTextField(title,{title=it},label={Text("Schedule title")},enabled=enabled)
    Row{
        FilterChip(interval,{interval=true},{Text("Interval")},enabled=enabled)
        FilterChip(!interval,{interval=false},{Text("Webhook")},enabled=enabled)
    }
    if(interval)OutlinedTextField(minutes,{minutes=it},label={Text("Minutes between runs (15–1440)")},enabled=enabled)
    else Text("An authenticated trigger is required for each run.")
    OutlinedTextField(runs,{runs=it},label={Text("Maximum runs (1–100)")},enabled=enabled)
    Text("Use a successful result for local AI")
    (listOf("")+nodes).forEach{ id->
        FilterChip(selected==id,{selected=id},{Text(id.ifEmpty{"No local AI"})},enabled=enabled)
    }
    if(selected.isNotEmpty()){
        OutlinedTextField(goal,{goal=it},label={Text("Recurring local objective")},enabled=enabled)
        Text("Use up to 600 characters and 1,000 UTF-8 bytes.")
        if(nodes.size<=7){
            Text("Process the answer")
            listOf("","text_stats","sha256").forEach{ value->
                FilterChip(tool==value,{tool=value},{Text(value.ifEmpty{"No further tool"})},enabled=enabled)
            }
        }
    }
    val valid=title.isNotBlank()&&title.length<=120 && (runs.toIntOrNull()?:0) in 1..100 &&
        (!interval || (minutes.toIntOrNull()?:0) in 15..1440) &&
        (selected.isEmpty() || (goal.isNotBlank()&&goal.length<=600&&goal.toByteArray().size<=1000))
    Button({
        val cmd=JSONObject().put("title",title).put("plan",plan).put("max_runs",runs.toInt())
            .put("trigger_kind",if(interval)"interval" else "webhook")
        if(interval)cmd.put("interval_minutes",minutes.toInt())
        if(selected.isNotEmpty()){
            cmd.put("objective_node",selected).put("objective",goal)
            if(tool.isNotEmpty()&&nodes.size<=7)cmd.put("answer_tool",tool)
        }
        if(cmd.toString().toByteArray().size<=48000)review(cmd.toString())
        else notice="This plan exceeds the mobile schedule limit."
    },enabled=valid&&enabled){Text("Review recurring authorization")}
    if(notice.isNotEmpty()) Text(notice)
}

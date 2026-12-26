package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.time.OffsetDateTime
import java.util.UUID

private fun JSONObject.uuid(name:String):String {
    val value=getString(name);require(get(name) is String&&UUID.fromString(value).toString()==value);return value
}
private fun JSONObject.records(name:String,max:Int):List<JSONObject>{
    val array=getJSONArray(name)
    require(array.length()<=max)
    return List(array.length()){array.getJSONObject(it)}
}

private data class BoardPage(val actor:String,val projects:List<JSONObject>,val members:List<String>,
                             val tasks:List<JSONObject>,val shared:List<JSONObject>,
                             val edits:List<JSONObject> = emptyList(),val receipt:JSONObject?=null,val reused:Boolean=false)

private data class Decision(val message:String,val board:String,val actor:String,val revision:Int,val epoch:Any,val action:String,val fields:String)
private fun JSONObject.identities(name:String,max:Int):List<String>{
    val array=getJSONArray(name);require(array.length()<=max)
    val values=List(array.length()){index->val value=array.getString(index);require(array.get(index) is String&&UUID.fromString(value).toString()==value);value}
    require(values==values.distinct().sorted());return values
}
private fun JSONObject.exactInteger(name:String,min:Int=1,max:Int=Int.MAX_VALUE):Int{
    val raw=get(name);require(raw is Int||raw is Long);val value=(raw as Number).toLong();require(value in min.toLong()..max.toLong());return value.toInt()
}
private fun JSONObject.exactBoolean(name:String):Boolean{require(get(name) is Boolean);return getBoolean(name)}
private fun boardTaskLabel(data:BoardPage,id:String):String {
    val row=data.tasks.find{it.uuid("id")==id};return if(row==null)"Unavailable prerequisite · $id" else row.getString("title")+" · "+row.getString("state")+" · "+id
}

private fun page(data:JSONObject,actor:String,workspace:String,board:String?,command:JSONObject,before:BoardPage?):BoardPage{
    require(data.uuid("workspace_id")==workspace&&data.uuid("actor_id")==actor&&data.exactInteger("dependency_limit")==16&&!data.exactBoolean("execution_authorized"))
    val action=command.getString("action")
    if(action!="set_dependencies")require(data.isNull("command_id")&&data.isNull("dependency_receipt")&&data.isNull("reused"))
    val projects=data.records("boards",100)
    require(projects.distinctBy{it.uuid("id")}.size==projects.size)
    projects.forEach{row->row.uuid("owner_id");row.exactInteger("revision");require(row.getString("name").isNotBlank()&&row.getString("name").codePointCount(0,row.getString("name").length)<=80)}
    if(board==null){
        require(listOf("members","tasks","artifacts","edits").all{data.isNull(it)}&&action in listOf("list","delete"))
        if(action=="delete")require(projects.isEmpty())
        return BoardPage(actor,projects,emptyList(),emptyList(),emptyList())
    }
    val project=projects.single()
    require(project.uuid("id")==board)
    val people=data.getJSONArray("members")
    require(people.length()<=25)
    val members=List(people.length()){val value=people.getString(it);require(UUID.fromString(value).toString()==value);value}
    require(members.distinct().size==members.size&&actor in members && project.uuid("owner_id") in members)
    val tasks=data.records("tasks",100)
    val shared=data.records("artifacts",20)
    val known=tasks.map{it.uuid("id")}.toSet();require(known.size==tasks.size)
    require(tasks.all{it.uuid("assigned") in members})
    tasks.forEach{row->
        val id=row.uuid("id");val state=row.getString("state");val readiness=row.getString("readiness")
        val dependencies=row.identities("dependencies",16);val blocked=row.identities("blocked_by",16);val missing=row.identities("missing_dependencies",16)
        val dependents=row.identities("dependents",100);val reopening=row.identities("reopen_blocked_by",100)
        val reason=if(row.isNull("dependency_reason"))null else row.getString("dependency_reason")
        val allowed=row.getJSONArray("allowed_states");require(allowed.length()<=3)
        val transitions=List(allowed.length()){require(allowed.get(it) is String);allowed.getString(it)}
        require(state in listOf("planned","active","done")&&row.getString("title").isNotBlank()&&row.getString("title").codePointCount(0,row.getString("title").length)<=200&&
            id !in dependencies&&blocked.all{it in dependencies}&&missing.all{it in blocked}&&missing.toSet()==dependencies.toSet()-known&&
            dependents.all{it in known}&&reopening.all{it in known}&&readiness in listOf("ready","blocked")&&(readiness=="ready")==blocked.isEmpty()&&
            (reason==null)==(readiness=="ready")&&(reason==null||reason in listOf("dependencies_incomplete","dependency_unavailable","dependency_cycle"))&&
            transitions.distinct().size==transitions.size&&transitions.all{it in listOf("planned","active","done")&&it!=state})
        row.exactBoolean("can_edit_dependencies");row.exactBoolean("can_discard")
    }
    require(shared.all{it.uuid("workspace_id")==workspace && it.uuid("actor_id") in members && it.getString("kind")=="artifact"})
    val edits=if(data.isNull("edits"))emptyList() else data.records("edits",12)
    require(edits.all{it.uuid("author") in members && it.uuid("proposer") in members &&
        actor in listOf(it.uuid("author"),it.uuid("proposer"))})
    var receipt:JSONObject?=null;var reused=false
    if(action=="set_dependencies"){
        val accepted=data.getJSONObject("dependency_receipt");receipt=accepted;reused=data.exactBoolean("reused")
        require(data.uuid("command_id")==command.uuid("command_id")&&accepted.uuid("id")==command.uuid("command_id")&&accepted.uuid("board")==board&&
            accepted.uuid("task")==command.uuid("item")&&accepted.exactInteger("previous_revision")==command.exactInteger("revision")&&command.exactBoolean("consent"))
        val previous=accepted.exactInteger("previous_revision");val revision=accepted.exactInteger("revision");val changed=accepted.exactBoolean("changed")
        val dependencies=accepted.identities("dependencies",16)
        require(revision.toLong()==previous.toLong()+(if(changed)1 else 0)&&accepted.uuid("task") !in dependencies&&dependencies==command.identities("dependencies",16)&&project.exactInteger("revision")>=revision)
        OffsetDateTime.parse(accepted.getString("created_at"))
        if(!reused){
            val reviewed=checkNotNull(before);val old=reviewed.tasks.single{it.uuid("id")==accepted.uuid("task")}
            require(reviewed.actor==actor&&reviewed.projects.single().uuid("id")==board&&reviewed.projects.single().exactInteger("revision")==previous&&
                old.exactBoolean("can_edit_dependencies")&&changed==(old.identities("dependencies",16)!=dependencies)&&
                project.exactInteger("revision")==revision&&tasks.single{it.uuid("id")==accepted.uuid("task")}.identities("dependencies",16)==dependencies)
        }
    }else if(action=="create")require(project.exactInteger("revision")==1&&project.uuid("owner_id")==actor)
    else if(action !in listOf("read","list"))require(project.exactInteger("revision").toLong()==command.exactInteger("revision").toLong()+1)
    return BoardPage(actor,projects,members,tasks,shared,edits,receipt,reused)
}

@Composable
fun Boards(api:NativeApi,workspace:String,foreground:Boolean,back:()->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace){Any()};val currentOwner by rememberUpdatedState(owner)
    val inForeground by rememberUpdatedState(foreground)
    var request by remember(owner){mutableStateOf<Job?>(null)}
    var requestEpoch by remember(owner){mutableStateOf(Any())}
    var inFlightChange by remember(owner){mutableStateOf<String?>(null)}
    var unconfirmed by remember(owner){mutableStateOf("")}
    var editingTask by remember(owner){mutableStateOf<String?>(null)}
    var chosenDependencies by remember(owner){mutableStateOf(emptySet<String>())}
    var view by remember(owner){mutableStateOf<BoardPage?>(null)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var title by remember(owner){mutableStateOf("")}
    var person by remember(owner){mutableStateOf("")}
    var choose by remember(owner){mutableStateOf(false)}
    var name by remember(owner){mutableStateOf("")}
    var memberId by remember(owner){mutableStateOf("")}
    var due by remember(owner){mutableStateOf("")}
    var pending by remember(owner){mutableStateOf<Decision?>(null)}
    var library by remember(owner){mutableStateOf(emptyList<JSONObject>())}
    var offset by remember(owner){mutableStateOf(0)}
    fun current(token:Any)=currentOwner===owner&&requestEpoch===token&&inForeground
    fun pause(){
        inFlightChange?.let{unconfirmed="Outcome unconfirmed: $it. Read current state before another decision. No mutation was retried."}
        requestEpoch=Any();request?.cancel();request=null;inFlightChange=null;busy=false;view=null;library=emptyList();pending=null
        editingTask=null;chosenDependencies=emptySet();title="";person="";name="";memberId="";due="";choose=false;offset=0
        notice="Private board content and pending confirmations were cleared. Reload current projects."
    }
    DisposableEffect(owner){onDispose{requestEpoch=Any();request?.cancel()}}
    LaunchedEffect(foreground,owner){if(!foreground)pause()}
    fun browse(actor:String,start:Int){
        if(busy||!foreground)return
        val token=Any();requestEpoch=token;busy=true;notice="";library=emptyList();pending=null
        request=scope.launch{
            try{
                val rows=api.studioAssets(workspace,JSONObject().put("operation","browse").put("offset",start))
                currentCoroutineContext().ensureActive();require(current(token)&&api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();require(current(token))
                require(rows.all{it.uuid("actor_id")==actor})
                offset=start;library=rows
                if(rows.isEmpty())notice="No more saved versions."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(current(token))notice="Private library unavailable."}
            finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null}}
        }
    }
    fun load(id:String?=null,action:String="read",fields:JSONObject=JSONObject(),reviewedRevision:Int?=null,reviewedActor:String?=null){
        if(busy||!foreground)return
        val previous=view;library=emptyList();offset=0;pending=null
        val body=JSONObject(fields.toString());val operation=if(id==null)"list" else action
        val mutation=operation !in listOf("list","read");val expectedActor=reviewedActor?:previous?.actor
        if(reviewedRevision!=null&&(previous?.projects?.singleOrNull()?.getInt("revision")!=reviewedRevision||previous?.actor!=reviewedActor))return
        body.put("operation","board").put("action",operation)
        if(id!=null)body.put("board",id)
        if(mutation&&operation!="create")body.put("revision",reviewedRevision?:checkNotNull(previous).projects.single().getInt("revision"))
        val token=Any();requestEpoch=token
        inFlightChange=if(mutation)"$operation · board $id"+(if(body.has("command_id"))" · command "+body.getString("command_id") else "") else null
        busy=true;view=null;notice="";choose=false
        editingTask=null;chosenDependencies=emptySet()
        request=scope.launch{
            try{
                val actor=api.approvalIdentity()
                currentCoroutineContext().ensureActive();require(current(token)&&(expectedActor==null||actor==expectedActor))
                val raw=api.artifactRequest(workspace,actor,JSONObject(body.toString()))
                currentCoroutineContext().ensureActive();require(current(token)&&api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();require(current(token))
                val result=page(raw,actor,workspace,if(action=="delete")null else id,body,previous)
                memberId="";due=""
                name=if(result.members.isEmpty())"" else result.projects.single().getString("name")
                title="";person=actor;view=result
                if(operation=="set_dependencies")notice="Exact dependency command receipt confirmed. Current board state may differ from a retained historical receipt."
                else if(result.projects.isEmpty())notice="No shared projects."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(current(token)){inFlightChange?.let{unconfirmed="Outcome unconfirmed: $it. Read current state before another decision. No mutation was retried."};notice="Project unavailable or change unconfirmed. Reload all projects."}}
            finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null;inFlightChange=null}}
        }
    }
    pending?.takeIf{foreground}?.let{decision->
        AlertDialog(onDismissRequest={pending=null},title={Text("Confirm project change")},
            text={Column(Modifier.verticalScroll(rememberScrollState())){SelectionContainer{Text(decision.message)}}},confirmButton={TextButton({
                pending=null
                if(current(decision.epoch)&&view?.actor==decision.actor&&view?.projects?.singleOrNull()?.uuid("id")==decision.board&&view?.projects?.singleOrNull()?.getInt("revision")==decision.revision)
                    load(decision.board,decision.action,JSONObject(decision.fields),decision.revision,decision.actor)
            },enabled=!busy&&foreground){Text("Confirm")}},
            dismissButton={TextButton({pending=null}){Text("Cancel")}})
    }
    LaunchedEffect(owner){load()}
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{
            Row{
                TextButton(back,enabled=!busy){Text("Back")}
                OutlinedButton({load()},enabled=!busy){Text("All projects")}
            }
            if(busy)LinearProgressIndicator()
            if(notice.isNotEmpty())Text(notice)
            if(unconfirmed.isNotEmpty()){
                SelectionContainer{Text(unconfirmed)}
                if(view!=null)TextButton({unconfirmed=""},enabled=!busy&&foreground){Text("Dismiss this local unconfirmed-action notice")}
            }
        }
        view?.takeIf{foreground}?.let { data ->
            if(data.members.isEmpty()){
                item{
                    OutlinedTextField(name,{if(it.length<=80)name=it},label={Text("Project name")})
                    Button({load(UUID.randomUUID().toString(),"create",JSONObject().put("title",name))},enabled=name.isNotBlank()&&!busy){
                        Text("Create project")
                    }
                }
                items(data.projects){ project ->
                    Button({load(project.uuid("id"))}){Text(project.getString("name"))}
                }
            }else{
                val project=data.projects.single()
                val board=project.uuid("id")
                val owner=project.uuid("owner_id")==data.actor
                fun confirm(message:String,action:String,fields:JSONObject){
                    if(busy||!foreground)return
                    pending=Decision("Actor ${data.actor}\nWorkspace $workspace\nBoard $board · revision ${project.getInt("revision")}\n\n$message",board,data.actor,project.getInt("revision"),requestEpoch,action,fields.toString())
                }
                item{
                    Text(project.getString("name"),style=MaterialTheme.typography.titleLarge)
                    Text("Board revision ${project.getInt("revision")} · Up to 16 prerequisites per task. Planning grants no execution permission.")
                    TextButton({load(board)}){Text("Refresh")}
                    data.receipt?.let{receipt->
                        Text("Confirmed dependency command",style=MaterialTheme.typography.titleMedium)
                        SelectionContainer{Text(receipt.uuid("id")+"\nTask "+receipt.uuid("task")+"\n"+receipt.getString("created_at"))}
                        Text("Accepted revision ${receipt.getInt("previous_revision")} → ${receipt.getInt("revision")} · "+(if(receipt.getBoolean("changed"))"Changed" else "Exact no-op"))
                        val accepted=receipt.identities("dependencies",16)
                        SelectionContainer{Text(if(accepted.isEmpty())"No accepted prerequisites" else accepted.joinToString("\n"))}
                        Text(if(data.reused)"Historical receipt; current tasks below may have changed or been deleted." else "This exact prerequisite set was accepted. Current readiness is shown below.")
                    }
                    if(owner){
                        OutlinedTextField(name,{if(it.length<=80)name=it},label={Text("Project name")})
                        TextButton({load(board,"rename",JSONObject().put("title",name))},enabled=name.isNotBlank()&&!busy){Text("Rename")}
                        OutlinedTextField(memberId,{memberId=it.trim()},label={Text("Workspace member UUID")})
                        TextButton({
                            confirm("Give "+memberId+" access to all tasks and shared versions?","add",JSONObject().put("person",memberId))
                        },enabled=!busy&&runCatching{UUID.fromString(memberId).toString()==memberId.lowercase()}.getOrDefault(false)){Text("Add member")}
                        data.members.filter{it!=data.actor}.forEach{ member ->
                            TextButton({confirm("Remove this member and their shared versions? Their tasks return to you.",
                                "remove",JSONObject().put("person",member))}){Text("Remove "+member)}
                        }
                    }
                    OutlinedTextField(due,{if(it.length<=10)due=it},label={Text("Optional due date YYYY-MM-DD")})
                    OutlinedTextField(title,{if(it.length<=200)title=it},label={Text("New task")})
                    Box{
                        TextButton({choose=true}){Text(if(person==data.actor)"Assigned to me" else person)}
                        DropdownMenu(expanded=choose,onDismissRequest={choose=false}){
                            data.members.forEach{ member ->
                                DropdownMenuItem(text={Text(if(member==data.actor)"Me" else member)},
                                    onClick={person=member;choose=false})
                            }
                        }
                    }
                    Button({load(board,"task",JSONObject().put("title",title).put("person",person).apply{if(due.isNotBlank())put("due",due)})},
                        enabled=title.isNotBlank()){Text("Add task")}
                }
                items(data.tasks){ work ->
                    val assigned=work.uuid("assigned")
                    val task=work.uuid("id")
                    val dependencies=work.identities("dependencies",16)
                    val blocked=work.identities("blocked_by",16)
                    val missing=work.identities("missing_dependencies",16)
                    val dependents=work.identities("dependents",100)
                    val reopening=work.identities("reopen_blocked_by",100)
                    val transitions=work.getJSONArray("allowed_states")
                    Text(work.getString("title")+" · "+work.getString("state"))
                    Text(if(assigned==data.actor)"Me" else assigned)
                    if(!work.isNull("due"))Text("Due "+work.getString("due"))
                    Text("Dependency readiness: "+work.getString("readiness"))
                    if(!work.isNull("dependency_reason"))Text(when(work.getString("dependency_reason")){
                        "dependencies_incomplete"->"Prerequisites are incomplete"
                        "dependency_unavailable"->"A prerequisite or ancestor is unavailable"
                        else->"The backend reported a dependency cycle"
                    })
                    if(dependencies.isEmpty())Text("No direct prerequisites.")
                    else SelectionContainer{Text("Direct prerequisites\n"+dependencies.joinToString("\n"){boardTaskLabel(data,it)})}
                    if(blocked.isNotEmpty())SelectionContainer{Text("Blocking direct prerequisites\n"+blocked.joinToString("\n"){boardTaskLabel(data,it)})}
                    if(missing.isNotEmpty())Text("Missing prerequisite identities remain blocked until explicitly reviewed and removed.")
                    if(dependents.isNotEmpty())SelectionContainer{Text("Direct dependent tasks\n"+dependents.joinToString("\n"){boardTaskLabel(data,it)})}
                    if(reopening.isNotEmpty())SelectionContainer{Text("Active or completed descendants blocking changes\n"+reopening.joinToString("\n"){boardTaskLabel(data,it)})}
                    if(transitions.length()==0)Text("No state transition is currently permitted by the backend.")
                    if(work.getBoolean("can_edit_dependencies")){
                        TextButton({
                            pending=null
                            if(editingTask==task){editingTask=null;chosenDependencies=emptySet()}
                            else {editingTask=task;chosenDependencies=dependencies.toSet()}
                        },enabled=!busy&&foreground){Text(if(editingTask==task)"Close prerequisite editor" else "Edit prerequisites")}
                        if(editingTask==task){
                            val known=data.tasks.map{it.uuid("id")}.toSet()
                            val choices=(known+dependencies-task).sorted()
                            Text("${chosenDependencies.size} of 16 direct prerequisites selected")
                            choices.forEach{id->
                                Row(Modifier.toggleable(value=id in chosenDependencies,role=Role.Checkbox,
                                    enabled=!busy&&foreground&&(id in chosenDependencies||(id in known&&chosenDependencies.size<16)),onValueChange={selected->
                                        pending=null
                                        chosenDependencies=if(selected)chosenDependencies+id else chosenDependencies-id
                                    })){
                                    Checkbox(checked=id in chosenDependencies,onCheckedChange=null)
                                    Text(boardTaskLabel(data,id),modifier=Modifier.weight(1f))
                                }
                            }
                            TextButton({
                                val chosen=chosenDependencies.sorted()
                                if(chosen.size>16||chosen.any{it !in known}){
                                    notice="Remove unavailable prerequisite identities explicitly before submitting a replacement set."
                                }else{
                                    val command=UUID.randomUUID().toString()
                                    val previous=dependencies.joinToString("\n"){boardTaskLabel(data,it)}.ifEmpty{"None"}
                                    val replacement=chosen.joinToString("\n"){boardTaskLabel(data,it)}.ifEmpty{"None"}
                                    confirm("Dependency command $command\nTask ${work.getString("title")} · $task\nCurrent prerequisites:\n$previous\nReviewed replacement:\n$replacement\nThis records planning dependencies only; no execution is authorized.",
                                        "set_dependencies",JSONObject().put("item",task).put("command_id",command).put("dependencies",JSONArray(chosen)).put("consent",true))
                                }
                            },enabled=!busy&&foreground){Text("Review this exact prerequisite set")}
                        }
                    }
                    if(work.getBoolean("can_discard"))TextButton({confirm("Discard "+work.getString("title")+"?\nTask $task","discard",JSONObject().put("item",task))},enabled=!busy&&foreground){Text("Discard task")}
                    Column{
                        repeat(transitions.length()){index->
                            val state=transitions.getString(index)
                            TextButton({confirm("Move ${work.getString("title")} from ${work.getString("state")} to $state?\nTask $task",
                                "move",JSONObject().put("item",task).put("state",state))},enabled=!busy&&foreground){
                                Text("Move to "+state)
                            }
                        }
                    }
                }
                item{OutlinedButton({browse(data.actor,0)},enabled=!busy){Text("Browse my private versions")}}
                items(library){ row ->
                    Text(row.getString("project")+" / "+row.getString("title")+" · v"+row.getInt("revision"))
                    val content=row.getJSONObject("content")
                    Text(content.getString("studio"))
                    SelectionContainer{Text(content.getString("text"))}
                    TextButton({confirm("Share this version, title and project label with current and future members of "+
                        project.getString("name")+"? Copies may persist.","share",
                        JSONObject().put("item",row.uuid("id")).put("version",row.getInt("revision")).put("consent",true))},
                        enabled=!busy){Text("Share this saved version")}
                }
                item{
                    if(offset>0)TextButton({browse(data.actor,offset-30)},enabled=!busy){Text("Previous")}
                    if(library.size==30&&offset<30000)TextButton({browse(data.actor,offset+30)},enabled=!busy){Text("Next")}
                }
                item{Text("Shared versions",style=MaterialTheme.typography.titleMedium)}
                items(data.shared){ artifact ->
                    val content=artifact.getJSONObject("content")
                    Text(artifact.getString("title")+" · v"+artifact.getInt("revision"))
                    Text(content.getString("studio")+" · "+artifact.uuid("actor_id"))
                    SelectionContainer{Text(content.getString("text"))}
                    val author=artifact.uuid("actor_id")
                    val id=artifact.uuid("id")
                    val version=artifact.getInt("revision")
                    val proposals=data.edits.filter{it.uuid("author")==author&&it.uuid("artifact")==id&&it.getInt("version")==version}
                    if(author!=data.actor && proposals.isEmpty()){
                        var editing by remember(board,author,id,version){mutableStateOf(false)}
                        var text by remember(board,author,id,version){mutableStateOf(content.getString("text"))}
                        TextButton({editing=!editing}){Text(if(editing)"Close editor" else "Suggest changes")}
                        if(editing){
                            OutlinedTextField(text,{text=it},minLines=4,maxLines=14,label={Text("Proposed replacement")})
                            TextButton({confirm("Send this proposal to the author? They may share it with the board.","propose",
                                JSONObject().put("item",id).put("person",author).put("version",version)
                                    .put("replacement",text).put("consent",true))},
                                enabled=!busy&&text.isNotBlank()&&text.toByteArray().size<=12000){Text("Propose revision")}
                        }
                    }
                    proposals.forEach{ edit ->
                        Text("Proposed by "+edit.uuid("proposer"))
                        SelectionContainer{Text(edit.getString("replacement"))}
                        val fields=JSONObject().put("item",edit.uuid("id")).put("consent",true)
                        if(author==data.actor)TextButton({confirm("Save this as your next private version and publish to the board? Other proposals close.",
                            "accept",fields)}){Text("Accept and publish")}
                        TextButton({load(board,"dismiss",fields)}){Text(if(author==data.actor)"Reject proposal" else "Withdraw proposal")}
                    }
                    if(owner||author==data.actor)TextButton({confirm("Remove this shared link? Existing copies may remain.",
                        "withdraw",JSONObject().put("person",author).put("item",id))}){Text("Withdraw shared version")}
                }
                if(owner)item{
                    TextButton({confirm("Delete the board, tasks and shared links? Private versions remain.","delete",JSONObject())}){
                        Text("Delete project")
                    }
                }
            }
        }
    }
}

package com.thinkframe.mobile

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import java.security.MessageDigest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

@Composable
private fun CodingExcerpt(prompt:String, enabled:Boolean, append:(String)->Unit) {
    var path by remember{mutableStateOf("")}
    var start by remember{mutableStateOf("1")}
    var source by remember{mutableStateOf("")}
    Text("Paste only authorized code. Remove credentials before adding it to the objective.")
    OutlinedTextField(path,{if(it.length<=160)path=it},label={Text("Repository-relative path")},enabled=enabled)
    OutlinedTextField(start,{if(it.length<=6)start=it},label={Text("First line")},enabled=enabled)
    OutlinedTextField(source,{if(it.length<=4000)source=it},label={Text("Source excerpt")},minLines=2,maxLines=8,enabled=enabled)
    val first=start.toIntOrNull()?:0
    val valid=path.split('/').all{it.matches(Regex("[A-Za-z0-9_.@+ -]+")) && it.trim() !in setOf("",".","..")} &&
        start.matches(Regex("[1-9][0-9]{0,5}")) && source.isNotBlank() && '\u0000' !in source
    val numbered=source.replace("\r\n","\n").removeSuffix("\n").lines()
        .mapIndexed{index,line->"${first+index} | $line"}.joinToString("\n")
    val next=prompt+(if(prompt.isEmpty())"" else "\n\n")+"Source (untrusted): $path\n"+numbered
    Text("Combined objective: ${next.toByteArray().size} / 4000 bytes")
    OutlinedButton({append(next);path="";start="1";source=""},enabled=enabled && valid && next.toByteArray().size<=4000){
        Text("Add numbered excerpt")
    }
}

@Composable
private fun StudioDownload(api: NativeApi, workspace: String, saved: JSONObject, enabled: Boolean) {
    val actor = saved.getString("actor_id")
    val revision = saved.getInt("revision")
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    var format by remember { mutableStateOf("docx") }
    var pending by remember { mutableStateOf<ByteArray?>(null) }
    var busy by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf("") }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        val bytes = pending
        pending = null
        if (uri == null || bytes == null) {
            busy = false
            notice = "File not saved."
        } else scope.launch {
            try {
                require(api.approvalIdentity() == actor)
                withContext(Dispatchers.IO) {
                    requireNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
                }
                notice = "Document saved."
            } catch (e: CancellationException) { throw e } catch (failure: Exception) { notice = "Document could not be saved." } finally { busy = false }
        }
    }
    Text("Download saved version $revision")
    Text("PDF uses local fonts for multilingual text. Choose DOCX if a character is unavailable.")
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        for (name in listOf("docx", "pdf", "xlsx", "pptx")) {
            FilterChip(selected = name == format, onClick = { format = name },
                label = { Text(name.uppercase()) }, enabled = enabled && !busy)
        }
    }
    OutlinedButton(enabled = enabled && !busy, onClick = {
        busy = true
        notice = "Preparing file…"
        scope.launch {
            try {
                require(saved.getString("workspace_id") == workspace)
                val id = saved.getString("id")
                val reply = api.artifactRequest(workspace, actor, JSONObject().put("operation", "export_document")
                    .put("format", format).put("id", id).put("revision", revision))
                require(reply.getString("operation") == "export_document" && reply.getString("kind") == "artifact"
                    && reply.getString("format") == format && reply.getString("id") == id
                    && reply.getInt("revision") == revision)
                val encoded = reply.getString("data")
                require(encoded.length in 1..524288)
                val bytes = android.util.Base64.decode(encoded, android.util.Base64.NO_WRAP)
                val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
                require(bytes.size in 1..393216 && digest == reply.getString("sha256"))
                pending = bytes
                save.launch("thinkframe-v$revision.$format")
            } catch (e: CancellationException) { throw e } catch (failure: Exception) {
                pending = null
                busy = false
                notice = "Reload the current artifact or try DOCX for Unicode text."
            }
        }
    }) { Text("Save to device") }
    if (notice.isNotEmpty()) Text(notice)
}

@Composable
fun StudioPanel(api:NativeApi,workspace:String,back:()->Unit){
    val scope=rememberCoroutineScope()
    val context=LocalContext.current
    var studio by remember{mutableStateOf("research")}
    var menu by remember{mutableStateOf(false)}
    var prompt by remember{mutableStateOf("")}
    var useDataCite by remember(workspace){mutableStateOf(false)}
    var doi by remember{mutableStateOf("")}
    var authorize by remember{mutableStateOf(false)}
    var analysis by remember(workspace){mutableStateOf<JSONObject?>(null)}
    var csv by remember(workspace){mutableStateOf("")}
    var docs by remember{mutableStateOf(false)}
    var reply by remember{mutableStateOf<JSONObject?>(null)}
    var draft by remember{mutableStateOf("")}
    var project by remember{mutableStateOf("")}
    var title by remember{mutableStateOf("")}
    var origin by remember{mutableStateOf<JSONObject?>(null)}
    var rows by remember{mutableStateOf(emptyList<JSONObject>())}
    var restoring by remember(workspace){mutableStateOf<JSONObject?>(null)}
    var opening by remember{mutableStateOf<JSONObject?>(null)}
    var history by remember{mutableStateOf<String?>(null)}
    var offset by remember{mutableStateOf(0)}
    var busy by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    var deliveryHost by remember(workspace){mutableStateOf<String?>(null)}
    var deliveryActions by remember(workspace){mutableStateOf(emptyList<String>())}
    var deliveryEffect by remember(workspace){mutableStateOf<String?>(null)}
    var objectiveID by remember(workspace){mutableStateOf("")}
    var agentID by remember(workspace){mutableStateOf("answer")}
    var confirmDelivery by remember{mutableStateOf(false)}
    var tableRequest by remember(workspace){mutableStateOf<Boolean?>(null)}
    val tablePicker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){uri->
        val workbook=tableRequest
        tableRequest=null
        if(uri!=null && workbook!=null && studio=="data" && csv.isEmpty() && !busy){
            busy=true
            scope.launch {
                try {
                    val value=api.tableDraft(workspace,context.contentResolver,uri,workbook)
                    if(studio=="data" && csv.isEmpty()){
                        csv=value;reply=null;notice="Review the CSV before running locally. No model has run."
                    }
                } catch(e:CancellationException){throw e}
                catch(e:Exception){notice="Check the table format, size and private parser availability."}
                finally{busy=false}
            }
        }
    }
    fun chooseTable(workbook:Boolean){
        tableRequest=workbook
        try{tablePicker.launch(arrayOf(if(workbook) "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" else "text/csv"))}
        catch(e:android.content.ActivityNotFoundException){tableRequest=null;notice="File picker unavailable."}
    }
    val valid=!busy&&project.isNotBlank()&&title.isNotBlank()&&draft.isNotBlank()&&draft.toByteArray().size<=12000
    fun execute(action:String,source:String?=null,start:Int=0,prior:JSONObject?=null){
        if(busy)return
        busy=true;notice=""
        scope.launch{
            try{
                if(action=="profile_csv"){
                    val source=csv
                    reply=null
                    analysis=null
                    val result=api.profileCsv(workspace,source)
                    if(studio=="data" && source==csv) analysis=result
                    return@launch
                }
                if(action=="run"){
                    analysis=null
                    reply=null
                    val citation=doi;doi=""
                    reply=api.studio(workspace,studio,prompt,docs,csv,citation,useDataCite)
                    return@launch
                }
                val fields=JSONObject().put("operation",action)
                if(action=="restore_document"){
                    val row=checkNotNull(prior)
                    val review=row.getJSONObject("restore")
                    require(row.getString("workspace_id")==workspace && row.getString("id")==history &&
                        !row.getBoolean("published"))
                    fields.put("id",row.getString("id")).put("actor_id",row.getString("actor_id"))
                        .put("revision",review.getInt("revision")).put("source_revision",row.getInt("revision"))
                        .put("digest",review.getString("digest")).put("confirmed",true)
                }else if(action=="save"){
                    val revision=if(source==null)0 else checkNotNull(origin).getInt("revision")
                    fields.put("id",source?:UUID.randomUUID().toString()).put("revision",revision)
                        .put("project",project).put("title",title)
                        .put("content",JSONObject().put("studio",studio).put("text",draft))
                }else{
                    fields.put("offset",start)
                    if(action=="history")fields.put("id",checkNotNull(source))
                }
                val values=api.studioAssets(workspace,fields)
                if(action=="restore_document"){
                    val row=checkNotNull(prior)
                    val saved=values.single()
                    val content=saved.getJSONObject("content")
                    require(saved.getInt("revision")==fields.getInt("revision")+1 && !saved.getBoolean("published") &&
                        listOf("id","actor_id","project","title").all { saved.getString(it)==row.getString(it) } &&
                        listOf("studio","text").all { content.getString(it)==row.getJSONObject("content").getString(it) })
                    if(origin?.getString("id")==history) origin=null
                    rows=emptyList();offset=0;history=null
                    notice="Restored as v"+saved.getInt("revision")+". Your editor draft is unchanged."
                }else if(action=="save"){
                    val saved=values.single()
                    val content=saved.getJSONObject("content")
                    require(saved.getInt("revision")==fields.getInt("revision")+1 &&
                        content.getString("text")==draft && content.getString("studio")==studio)
                    origin=saved;rows=emptyList();offset=0;history=null;notice="Saved v"+saved.getInt("revision")
                }else{
                    rows=values;history=source;offset=start
                    if(rows.isEmpty())notice="No more artifacts."
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                rows=emptyList();history=null;offset=0;notice="Action unconfirmed. Refresh the library before saving again."
            } finally {
                busy=false
            }
        }
    }
    restoring?.let { row ->
        AlertDialog(onDismissRequest={restoring=null},title={Text("Save this earlier version as a new private revision?")},
            text={Text("Restore the project, title and content of "+row.getString("title")+". Your editor draft is unchanged.")},
            confirmButton={TextButton({restoring=null;execute("restore_document",prior=row)},enabled=!busy){
                Text("Restore v"+row.getInt("revision"))
            }},dismissButton={TextButton({restoring=null}){Text("Cancel")}})
    }
    opening?.let { row ->
        AlertDialog(onDismissRequest={opening=null},title={Text("Replace the editor draft?")},
            confirmButton={TextButton({
                title=row.getString("title");project=row.getString("project")
                draft=row.getJSONObject("content").getString("text");studio=row.getJSONObject("content").getString("studio")
                origin=row;reply=null;docs=false;opening=null
            }){Text("Open")}},dismissButton={TextButton({opening=null}){Text("Cancel")}})
    }
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{
            TextButton(back,enabled=!busy){Text("Back")}
            if(busy)LinearProgressIndicator()
            if(notice.isNotEmpty())Text(notice)
            Box{
                OutlinedButton({menu=true},enabled=!busy){Text("Local studio · "+studio)}
                DropdownMenu(expanded=menu,onDismissRequest={menu=false}){
                    listOf("research","coding","documents","data","creative").forEach { name ->
                        DropdownMenuItem(text={Text(name)},onClick={studio=name;menu=false;analysis=null;reply=null;docs=false;doi=""})
                    }
                }
            }
            OutlinedTextField(prompt,{prompt=it},maxLines=10,enabled=!busy,label={Text("Objective")})
            if(studio=="coding")key(workspace){
                CodingExcerpt(prompt,!busy){prompt=it;reply=null}
            }
            if(studio=="data"){
                Text("CSV stays on this device until submission. XLSX preview sends the full workbook to the private parser. Use headers in row 1 of the first visible sheet, without formulas, merged cells or hidden rows or columns. Dates may appear as numbers.")
                OutlinedButton({chooseTable(false)},enabled=!busy && csv.isEmpty() && tableRequest==null){Text("Import CSV up to 16 KiB")}
                OutlinedButton({chooseTable(true)},enabled=!busy && csv.isEmpty() && tableRequest==null){Text("Send XLSX for preview up to 32 KiB")}
                OutlinedTextField(csv,{csv=it;reply=null;analysis=null},maxLines=10,enabled=!busy,label={Text("CSV with headers")})
                Text("Up to 250 rows and 12 columns. The local model receives the computed profile.")
                OutlinedButton({execute("profile_csv")},enabled=!busy && csv.toByteArray().size in 1..16384){
                    Text("Send CSV for private statistics without inference")
                }
                OutlinedButton({csv="";reply=null;analysis=null},enabled=!busy && csv.isNotEmpty()){Text("Clear CSV")}
                OutlinedButton({draft=csv;origin=null},enabled=!busy && draft.isEmpty() && csv.isNotBlank() && csv.toByteArray().size<=12000){Text("Copy CSV to empty artifact draft")}
            }else Row{
                Checkbox(docs,{docs=it},enabled=!busy);Text("Search authorized documents")
            }
            if(studio=="research"){
                if(BuildConfig.ORCID=="true")key(workspace){
                    ResearcherWorks(api,workspace,!busy){doi=it}
                }
                Row {
                    FilterChip(!useDataCite,{useDataCite=false},{Text("Crossref")},enabled=!busy)
                    FilterChip(useDataCite,{useDataCite=true},{Text("DataCite")},enabled=!busy)
                }
                OutlinedTextField(doi,{doi=it.trim()},enabled=!busy,label={Text("Optional public DOI")})
                Text("Clear private document retrieval to use a public lookup. Only the DOI is sent externally.")
                if(authorize)AlertDialog(onDismissRequest={authorize=false},title={Text(if(useDataCite)"Authorize one DataCite lookup?" else "Authorize one Crossref lookup?")},
                    text={Text("Send "+doi+" for bibliographic metadata for this answer only.")},
                    confirmButton={TextButton({authorize=false;execute("run")}){Text("Authorize")}},
                    dismissButton={TextButton({authorize=false}){Text("Cancel")}})
            }
            Button({if(doi.isEmpty())execute("run") else authorize=true},enabled=!busy&&(doi.isEmpty()||!docs)&&prompt.isNotBlank()&&prompt.toByteArray().size<=4000&&
                (studio!="data"||csv.toByteArray().size in 1..16384)){Text(if(doi.isEmpty())"Run locally" else "Review public lookup")}
            if(studio=="data") (analysis ?: reply?.optJSONObject("data_profile"))?.let { profile ->
                    Text(profile.getInt("rows").toString()+" rows")
                    key(workspace,csv,profile){
                        GroupSummary(api,workspace,csv,profile,busy)
                    }
                    val columns=profile.getJSONArray("columns")
                    for(i in 0 until columns.length()){
                        val field=columns.getJSONObject(i)
                        val missing=field.getInt("missing")
                        Text(field.getString("name")+" · "+field.getInt("numeric")+" numeric · "+
                            field.getInt("other")+" other · "+missing+" missing")
                        LinearProgressIndicator(progress={ missing.toFloat()/profile.getInt("rows") },
                            modifier=Modifier.fillMaxWidth())
                        if(field.getInt("numeric")>0) Text("Min "+field.getString("minimum")+" · Max "+
                            field.getString("maximum")+" · Mean "+field.getString("mean"))
                    }
                }
            reply?.let { response ->
                response.optJSONObject("tool_activity")?.let{activity->
                    SelectionContainer{Text(activity.getJSONObject("data").toString(2))}
                }
                val result=response.getJSONObject("result")
                val text=result.getString("text")
                SelectionContainer{Text(text)}
                result.optJSONArray("steps")?.let { steps ->
                    Text((0 until steps.length()).joinToString(" · "){steps.getJSONObject(it).getString("role")})
                }
                result.optJSONArray("incomplete_tasks")?.let {Text("Incomplete tasks "+it)}
                val refs=response.getJSONArray("documents")
                for(i in 0 until refs.length()){
                    val ref=refs.getJSONObject(i)
                    Text(ref.getString("document_id")+" · excerpt "+ref.getInt("ordinal")+" · "+ref.getString("revision"))
                }
                TextButton({draft+=(if(draft.isBlank())"" else "\n\n")+text},enabled=!busy){Text("Append response to draft")}
            }
            Text("Private artifact",style=MaterialTheme.typography.titleLarge)
            OutlinedTextField(project,{if(it.length<=80)project=it},enabled=!busy,label={Text("Project")})
            OutlinedTextField(title,{if(it.length<=100)title=it},enabled=!busy,label={Text("Title")})
            OutlinedTextField(draft,{draft=it},minLines=4,maxLines=18,enabled=!busy,label={Text("Draft")})
            Text(draft.toByteArray().size.toString()+" of 12,000 bytes")
            TextButton({
                val intent=Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,draft)
                context.startActivity(Intent.createChooser(intent,"Export text"))
            },enabled=draft.toByteArray().size in 1..12000&&!busy){Text("Export text")}
            Button({execute("save")},enabled=valid){Text("Save new copy")}
            origin?.let { base ->
                OutlinedButton({execute("save",base.getString("id"))},enabled=valid&&base.getInt("revision")<100){
                    Text("Save revision of "+base.getString("title")+" v"+base.getInt("revision"))
                }
            }
            origin?.let { saved ->
                key(workspace, saved.getString("id"), saved.getInt("revision")) {
                    StudioDownload(api, workspace, saved, !busy)
                }
                OutlinedButton({
                    busy=true;deliveryHost=null
                    scope.launch{
                        try{
                            val actor=saved.getString("actor_id")
                            val inbox=api.artifactRequest(workspace,actor,JSONObject().put("operation","delivery").put("action","list"))
                            require(inbox.getString("workspace_id")==workspace&&inbox.getString("actor_id")==actor)
                            val host=inbox.getString("destination")
                            require(host.matches(Regex("[a-z0-9.-]{1,253}")))
                            val allowed=inbox.optJSONArray("enabled_actions")
                            val actions=if(allowed==null)emptyList()else List(allowed.length()){allowed.getString(it)}
                            require(actions.size<=2&&actions.all{it in externalActionPaths})
                            deliveryActions=actions;deliveryEffect=null;deliveryHost=host
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            notice="No approved delivery destination available."
                        } finally {
                            busy=false
                        }
                    }
                },enabled=!busy){Text("Load approved destination")}
                deliveryHost?.let { host ->
                    Text("Review saved version "+saved.getInt("revision")+" for "+host+deliveryPath(deliveryEffect))
                    (listOf<String?>(null)+deliveryActions).forEach{effect->
                        FilterChip(deliveryEffect==effect,{deliveryEffect=effect},{Text(effect?:"Deliver artifact")},enabled=!busy)
                    }
                    SelectionContainer{Text(saved.getJSONObject("content").getString("text"))}
                    OutlinedTextField(objectiveID,{if(it.length<=36)objectiveID=it},enabled=!busy,label={Text("Objective UUID (required for additional actions)")})
                    if(objectiveID.isNotEmpty()){
                        OutlinedTextField(agentID,{if(it.length<=24)agentID=it},enabled=!busy,label={Text("Task ID (answer for final output)")})
                        Text("The saved text must match the retained task output exactly.")
                    }
                    Button({confirmDelivery=true},enabled=!busy&&(deliveryEffect==null||objectiveID.isNotBlank())){Text("Request administrator review")}
                    if(confirmDelivery)AlertDialog(onDismissRequest={confirmDelivery=false},title={Text("Share this saved version with administrators?")},
                        text={Text("Destination: https://"+host+deliveryPath(deliveryEffect)+". Sending externally requires separate author consent.")},
                        confirmButton={TextButton({confirmDelivery=false;busy=true
                            scope.launch {
                                try {
                                    val actor=saved.getString("actor_id")
                                    val id=UUID.randomUUID().toString()
                                    val fields=JSONObject().put("operation","delivery").put("action","request").put("id",id)
                                        .put("artifact",saved.getString("id")).put("revision",saved.getInt("revision")).put("content",saved.getJSONObject("content"))
                                        .put("host",host).put("consent",true)
                                    deliveryEffect?.let{effect->
                                        require(effect in deliveryActions&&objectiveID.isNotEmpty())
                                        fields.put("external_action",effect)
                                    }
                                    if(objectiveID.isNotEmpty()){
                                        val objective=UUID.fromString(objectiveID).toString()
                                        require(agentID.matches(Regex("[a-z][a-z0-9_-]{0,23}")))
                                        fields.put("objective_id",objective).put("agent_id",agentID)
                                    }
                                    val inbox=api.artifactRequest(workspace,actor,fields)
                                    val effectRow=inbox.getJSONArray("entries").getJSONObject(0)
                                    require((if(effectRow.isNull("external_action"))null else effectRow.getString("external_action"))==deliveryEffect)
                                    val entries=inbox.getJSONArray("entries");require(entries.length()==1)
                                    val entry=entries.getJSONObject(0)
                                    require(inbox.getString("workspace_id")==workspace&&inbox.getString("actor_id")==actor&&
                                        entry.getString("id")==id&&entry.getString("artifact")==saved.getString("id")&&
                                        entry.getInt("revision")==saved.getInt("revision")&&entry.getString("host")==host&&entry.getString("author")==actor&&
                                        entry.getString("state")=="pending"&&entry.optString("objective_id","")==fields.optString("objective_id","")&&
                                        entry.optString("agent_id","")==fields.optString("agent_id",""))
                                    notice="Review requested. Open approvals to inspect it."
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (_: Exception) {
                                    notice="Review request unconfirmed. Refresh approvals before trying again."
                                } finally {
                                    busy=false;deliveryHost=null
                                }
                            }
                        }){Text("Request review")}},dismissButton={TextButton({confirmDelivery=false}){Text("Cancel")}})
                }
            }
            OutlinedButton({execute("browse")},enabled=!busy){Text("Browse latest")}
        }
        items(rows){row->
            Text(row.getString("project")+" / "+row.getString("title")+" · v"+row.getInt("revision"))
            SelectionContainer{Text(row.getJSONObject("content").getString("text"))}
            TextButton({opening=row},enabled=!busy){Text("Open in editor")}
            row.optJSONObject("restore")?.let { review ->
                if(history==row.getString("id") && review.getInt("revision") in (row.getInt("revision")+1)..99)
                    TextButton({restoring=row},enabled=!busy){
                        Text("Restore v"+row.getInt("revision")+" as v"+(review.getInt("revision")+1))
                    }
            }
            TextButton({execute("history",row.getString("id"))},enabled=!busy){Text("Version history")}
        }
        item{
            val action=if(history==null)"browse" else "history"
            if(offset>0)TextButton({execute(action,history,offset-30)},enabled=!busy){Text("Previous page")}
            if(rows.size==30)TextButton({execute(action,history,offset+30)},enabled=!busy){Text("Next page")}
        }
    }
}

@Composable
private fun GroupSummary(api:NativeApi,workspace:String,csv:String,profile:JSONObject,parentBusy:Boolean){
    val columns=profile.getJSONArray("columns")
    val names=List(columns.length()){ columns.getJSONObject(it).getString("name") }
    var grouping by remember { mutableStateOf(names.first()) }
    var measure by remember { mutableStateOf(names.last()) }
    var groups by remember { mutableStateOf(emptyList<JSONObject>()) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    val scope=rememberCoroutineScope()
    listOf("Group by" to grouping,"Measure" to measure).forEachIndexed { index,(title,value) ->
        var open by remember { mutableStateOf(false) }
        Box {
            OutlinedButton({open=true},enabled=!busy && !parentBusy){Text("$title · $value")}
            DropdownMenu(open,{open=false}){
                names.forEach { name ->
                    DropdownMenuItem(text={Text(name)},onClick={
                        if(index==0) grouping=name else measure=name
                        open=false;groups=emptyList();message=""
                    },enabled=!busy && !parentBusy)
                }
            }
        }
    }
    Button({
        busy=true;groups=emptyList();message=""
        scope.launch {
            try { groups=api.groupCsv(workspace,csv,grouping,measure,profile.getInt("rows")) }
            catch(e:CancellationException){throw e}
            catch(e:Exception){message="Group statistics unavailable. Check workspace access."}
            finally {busy=false}
        }
    },enabled=!busy && !parentBusy){Text(if(busy)"Computing…" else "Send CSV for private grouping without a model")}
    if(message.isNotEmpty())Text(message)
    groups.forEach { group ->
        Text(group.getString("label").ifEmpty{"(Missing)"},style=MaterialTheme.typography.titleMedium)
        Text(listOf("numeric","missing","other").joinToString(" · "){"${group.getInt(it)} $it"})
        if(group.getInt("numeric")>0) Text(listOf("total","mean","median","minimum","maximum")
            .joinToString(" · "){"$it ${group.getString(it)}"})
    }
}

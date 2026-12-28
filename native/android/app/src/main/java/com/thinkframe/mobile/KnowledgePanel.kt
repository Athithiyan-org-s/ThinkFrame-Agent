package com.thinkframe.mobile

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

private data class PendingRebuild(val document: String, val request: String)

private fun Any.asRows(limit:Int=100):List<JSONObject>{
    val array=this as JSONArray
    require(array.length()<=limit)
    return List(array.length()){array.getJSONObject(it)}
}

@Composable
fun KnowledgePanel(api:NativeApi,workspace:String,foreground:Boolean,back:()->Unit){
    key(workspace) { WorkspaceKnowledge(api,workspace,foreground,back) }
}

@Composable
private fun WorkspaceKnowledge(api:NativeApi,workspace:String,foreground:Boolean,back:()->Unit){
    var reviewIndexes by remember(workspace){mutableStateOf(false)}
    var lifecycle by remember(workspace){mutableStateOf(false)}
    var lifecycleKind by remember(workspace){mutableStateOf<String?>(null)}
    var lifecycleID by remember(workspace){mutableStateOf<String?>(null)}
    var lifecycleOrdinal by remember(workspace){mutableStateOf<Int?>(null)}
    if(lifecycle){KnowledgeLifecyclePanel(api,workspace,foreground,lifecycleKind,lifecycleID,lifecycleOrdinal){lifecycle=false};return}
    val scope=rememberCoroutineScope()
    var documents by remember{mutableStateOf(emptyList<JSONObject>())}
    var groups by remember{mutableStateOf(emptyMap<String,String>())}
    var jobs by remember{mutableStateOf(emptyList<JSONObject>())}
    var notes by remember{mutableStateOf(emptyList<JSONObject>())}
    var hits by remember{mutableStateOf(emptyList<JSONObject>())}
    var collection by remember{mutableStateOf("")}
    var query by remember{mutableStateOf("")}
    var searchMethod by remember{mutableStateOf("text")}
    var title by remember(workspace){mutableStateOf("")}
    var content by remember(workspace){mutableStateOf("")}
    var pendingIngest by remember(workspace){mutableStateOf<String?>(null)}
    var rebuild by remember(workspace){mutableStateOf<PendingRebuild?>(null)}
    var media by remember(workspace){mutableStateOf("text/plain")}
    var note by remember{mutableStateOf("")}
    var days by remember{mutableStateOf("30")}
    var busy by remember{mutableStateOf(false)}
    var message by remember{mutableStateOf("")}
    val resolver=LocalContext.current.contentResolver
    var includeImages by remember(workspace){mutableStateOf(false)}
    val picker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){ uri ->
        if(uri!=null && !busy && pendingIngest==null && content.isEmpty())scope.launch{
            busy=true;message=""
            try{
                val recognize=includeImages
                includeImages=false
                val (text,type)=api.knowledgeDraft(workspace,resolver,uri,recognize)
                if(content.isEmpty()){content=text;media=type}
                message="Review and edit extracted text before queuing ingestion."
            }catch(e:CancellationException){throw e} catch(_:Exception){message="Unable to extract this file. Check the format, size and parser settings."} finally{busy=false}
        }
    }
    fun run(operation:String,id:String?=null){
        if(busy)return
        busy=true;message="";hits=emptyList()
        scope.launch{
            try{
                val body=JSONObject()
                when(operation){
                    "search"->{
                        body.put("query",query).put("method",searchMethod)
                        if(collection.isNotBlank())body.put("collection",collection.trim())
                        val rows=api.knowledge(workspace,operation,body).asRows(20)
                        for(row in rows){
                            UUID.fromString(row.getString("document_id"))
                            require(row.getString("revision").matches(Regex("[0-9a-f]{64}")) &&
                                row.getInt("ordinal") in 0..511 && row.getString("content").length<=2048)
                        }
                        hits=rows;message=rows.size.toString()+" passages"
                        return@launch
                    }
                    "ingest","reindex"->{
                        val key = if(operation=="ingest") pendingIngest ?: UUID.randomUUID().toString()
                        else {
                            val target=checkNotNull(id)
                            val request=rebuild ?: PendingRebuild(target, UUID.randomUUID().toString())
                            require(request.document==target)
                            rebuild=request
                            request.request
                        }
                        body.put("id",key)
                        if(operation=="ingest"){
                            pendingIngest=key
                            body.put("visibility","private").put("title",title)
                                .put("content",content).put("media_type",media)
                        }else body.put("document_id",checkNotNull(id))
                        val job=api.knowledge(workspace,operation,body) as JSONObject
                        require(job.getString("id")==key && (operation=="ingest"||job.getString("document_id")==id))
                        UUID.fromString(job.getString("document_id"))
                        require(job.getString("state") in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
                        if(operation=="reindex")rebuild=null
                        if(operation=="ingest"){pendingIngest=null;title="";content="";media="text/plain";includeImages=false}
                    }
                    "remember"->{
                        body.put("content",note).put("visibility","private").put("retention_days",days.toInt())
                        UUID.fromString(api.knowledge(workspace,operation,body) as String)
                        note=""
                    }
                    "file"->{
                        body.put("document_id",checkNotNull(id))
                            .put("collection",if(collection.isBlank())JSONObject.NULL else collection.trim())
                        require(api.knowledge(workspace,operation,body)==true)
                    }
                }
                suspend fun rows(op:String)=api.knowledge(workspace,op,JSONObject()).asRows()
                val docs=rows("documents")
                val folders=rows("filing").associate{it.getString("document_id") to it.getString("collection")}
                val memory=rows("memories")
                val queue=rows("ingests")
                rebuild?.let { request ->
                    if(queue.any { it.optString("id")==request.request && it.optString("document_id")==request.document &&
                        it.optString("state") in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required") })rebuild=null
                }
                documents=docs;notes=memory;jobs=queue;groups=folders
                message=docs.size.toString()+" documents · "+memory.size+" memories"
            }catch(e:CancellationException){throw e} catch(_:Exception){
                documents=emptyList();notes=emptyList();jobs=emptyList();groups=emptyMap()
                message="Unavailable or change unconfirmed. Refresh before resubmitting."
            }finally{busy=false}
        }
    }
    if(reviewIndexes){
        KnowledgeIndexReview(api,workspace,foreground){reviewIndexes=false}
        return
    }
    LaunchedEffect(workspace){run("list")}
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{
            Row{
                TextButton(back,enabled=!busy){Text("Back")}
                OutlinedButton({run("list")},enabled=!busy){Text("Refresh library")}
            }
            OutlinedButton({lifecycleKind=null;lifecycleID=null;lifecycleOrdinal=null;lifecycle=true},enabled=!busy&&foreground){Text("Source retention, exact citations and deletion history")}
            OutlinedButton({reviewIndexes=true},enabled=!busy && foreground){Text("Review duplicates and local indexes")}
            if(busy)LinearProgressIndicator()
            Text(message)
            OutlinedTextField(collection,{if(it.length<=80){collection=it;hits=emptyList()}},
                enabled=!busy,label={Text("Collection or blank for all")})
            OutlinedTextField(query,{if(it.length<=256){query=it;hits=emptyList()}},
                enabled=!busy,label={Text("Query")})
            Text("Search method")
            for ((method, label) in listOf("text" to "Full text", "vector" to "Local vector", "hybrid" to "Full text and local vector")) {
                Row {
                    RadioButton(searchMethod==method,{searchMethod=method;hits=emptyList()},enabled=!busy)
                    Text(label)
                }
            }
            Button({run("search")},enabled=!busy&&query.isNotBlank()){Text("Search authorized passages")}
        }
        items(hits){ row ->
            SelectionContainer{Text(row.getString("content")+"\n"+row.getString("document_id")+" · excerpt "+
                row.getInt("ordinal")+" · character "+row.getInt("start_character")+" · "+row.getString("revision"))}
            TextButton({lifecycleKind="document";lifecycleID=row.getString("document_id");lifecycleOrdinal=row.getInt("ordinal");lifecycle=true},enabled=!busy&&foreground){Text("Read current exact citation")}
        }
        item{
            Text("Private document",style=MaterialTheme.typography.titleLarge)
            val editable = !busy && pendingIngest == null
            Row{ Checkbox(includeImages,{includeImages=it},enabled=editable);Text("Recognize up to three embedded office PNGs, including potentially hidden text") }
            Text("Up to 32 KiB. UTF-8 text, Markdown, CSV and JSON stay on this device until ingestion. Office files, PDFs and PNGs go to the workspace for extraction. Review the draft before saving.")
            OutlinedButton({picker.launch((previewFormats.keys + knowledgeTextTypes).toTypedArray())},enabled=editable&&content.isEmpty()){
                Text("Choose file for text extraction")
            }
            OutlinedTextField(title,{if(it.length<=160)title=it},enabled=editable,label={Text("Document title")})
            Text("Document format")
            knowledgeTextTypes.chunked(2).forEach { formats ->
                Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                    formats.forEach { type ->
                        FilterChip(selected=media==type,onClick={media=type},enabled=editable,
                            label={Text(when(type){"text/plain"->"Plain text";"text/markdown"->"Markdown";"text/csv"->"CSV";else->"JSON"})})
                    }
                }
            }
            OutlinedTextField(content,{if(it.toByteArray().size<=32768)content=it},enabled=editable,
                maxLines=12,label={Text("Document content · up to 32 KiB")})
            Button({run("ingest")},enabled=!busy&&title.isNotBlank()&&content.isNotBlank()){
                Text(if(pendingIngest==null) "Queue private ingestion" else "Retry same document")
            }
            if(pendingIngest!=null){
                Text("Unconfirmed request $pendingIngest. Check ingestion jobs before starting a new request.")
                TextButton({pendingIngest=null},enabled=!busy){Text("Abandon retry and edit")}
            }
            Text("Ingestion jobs",style=MaterialTheme.typography.titleMedium)
            rebuild?.let { request ->
                Text("Unconfirmed rebuild "+request.request+" for "+request.document)
                TextButton({run("reindex",request.document)},enabled=!busy){Text("Retry same rebuild")}
                TextButton({rebuild=null},enabled=!busy){Text("Abandon retry without cancelling the job")}
            }
        }
        items(jobs){row->Text(row.getString("state")+" · "+row.getString("document_id")+" · request "+row.getString("id"))}
        item{Text("Documents",style=MaterialTheme.typography.titleLarge)}
        items(documents){row->
            val id=row.getString("id")
            Text(row.getString("title")+" · "+row.getString("visibility")+" · "+(groups[id]?:"Unfiled"))
            Text("Expires "+row.getString("expires_at"))
            SelectionContainer{Text(id)}
            TextButton({run("file",id)},enabled=!busy){
                Text(if(collection.isBlank())"Remove from collection" else "File in "+collection)
            }
            val ownJobs=jobs.filter { it.optString("document_id")==id }
            if(row.getString("visibility")=="private" || ownJobs.isNotEmpty()){
                val unresolved=ownJobs.any { it.optString("state") in setOf("queued","running","reconciliation_required") }
                TextButton({run("reindex",id)},enabled=!busy && rebuild==null && !unresolved){Text("Rebuild local search index")}
            }
            TextButton({lifecycleKind="document";lifecycleID=id;lifecycleOrdinal=null;lifecycle=true},enabled=!busy&&foreground){Text("Review source retention or deletion")}
        }
        item{
            Text("Memory",style=MaterialTheme.typography.titleLarge)
            OutlinedTextField(note,{if(it.toByteArray().size<=1024)note=it},enabled=!busy,label={Text("Private preference")})
            OutlinedTextField(days,{if(it.length<=2)days=it},enabled=!busy,label={Text("Keep for 1–90 days")})
            Button({run("remember")},enabled=!busy&&note.isNotBlank()&&(days.toIntOrNull()?:0) in 1..90){
                Text("Save private memory")
            }
        }
        items(notes){row->
            Text(row.getString("content"))
            Text(row.getString("visibility")+" · expires "+row.getString("expires_at"))
            TextButton({lifecycleKind="memory";lifecycleID=row.getString("id");lifecycleOrdinal=null;lifecycle=true},enabled=!busy&&foreground){Text("Review memory retention or deletion")}
        }
    }
}

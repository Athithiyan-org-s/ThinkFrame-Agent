package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.util.UUID

@Composable
fun KnowledgeLifecyclePanel(api:NativeApi,workspace:String,foreground:Boolean,initialKind:String?=null,
    initialID:String?=null,initialOrdinal:Int?=null,onBack:()->Unit){
    val scope=rememberCoroutineScope();val owner=remember(api,workspace){Any()};val currentOwner by rememberUpdatedState(owner)
    val inForeground by rememberUpdatedState(foreground)
    var request by remember(owner){mutableStateOf<Job?>(null)}
    var requestEpoch by remember(owner){mutableStateOf(Any())}
    var actor by remember(owner){mutableStateOf<String?>(null)}
    var report by remember(owner){mutableStateOf<JSONObject?>(null)}
    var kind by remember(owner){mutableStateOf(initialKind?:"document")}
    var identifier by remember(owner){mutableStateOf(initialID?:"")}
    var ordinal by remember(owner){mutableStateOf((initialOrdinal?:0).toString())}
    var expiry by remember(owner){mutableStateOf("")}
    var before by remember(owner){mutableStateOf<JSONObject?>(null)}
    var pages by remember(owner){mutableStateOf<List<JSONObject?>>(emptyList())}
    var review by remember(owner){mutableStateOf<JSONObject?>(null)}
    var reviewedSource by remember(owner){mutableStateOf<JSONObject?>(null)}
    var consent by remember(owner){mutableStateOf(false)}
    var recovery by remember(owner){mutableStateOf<JSONObject?>(null)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    fun pause(){request?.cancel();request=null;requestEpoch=Any();busy=false;report=null;review=null;reviewedSource=null;consent=false
        notice=if(recovery==null)"Read source metadata again after returning to the app." else "A source change remains unconfirmed. Read current metadata or recent history."}
    DisposableEffect(owner){onDispose{request?.cancel()}}
    LaunchedEffect(foreground){if(!foreground)pause()}
    fun send(input:JSONObject){
        if(busy||!foreground)return
        val command=JSONObject(input.toString());val action=command.getString("action");val mutation=action in listOf("retention","forget")
        if(mutation&&(!consent||review?.optString("command_id")!=command.optString("command_id")||recovery!=null))return
        if(action!="list"&&runCatching{val id=command.getString("source_id");UUID.fromString(id).toString()==id}.getOrDefault(false).not()){
            notice="Use an exact valid source UUID.";return
        }
        val expectedActor=actor;val oldRecovery=recovery;val token=Any();requestEpoch=token
        if(mutation)recovery=JSONObject().put("source_kind",command.getString("source_kind")).put("source_id",command.getString("source_id")).put("command_id",command.getString("command_id"))
        busy=true;review=null;reviewedSource=null;consent=false;notice="Reading authoritative source metadata and receipts…"
        request=scope.launch{
            try{
                val identity=api.approvalIdentity()
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&(expectedActor==null||expectedActor==identity))
                val raw=api.templateCommand(workspace,identity,"knowledgeLifecycle",JSONObject(command.toString()))
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&api.approvalIdentity()==identity)
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground)
                val value=confirmedKnowledgeLifecycle(raw,workspace,identity,command);actor=identity;report=value
                value.optJSONObject("source")?.let{kind=it.getString("source_kind");identifier=it.getString("source_id");expiry=it.getString("expires_at")}
                if(mutation||(action=="read"&&value.optString("source_id")==oldRecovery?.optString("source_id")&&value.optString("source_kind")==oldRecovery?.optString("source_kind"))||
                    knowledgeLifecycleRows(value.getJSONArray("history")).any{it.getString("command_id")==oldRecovery?.optString("command_id")})recovery=null
                notice=if(mutation)"Exact command receipt confirmed. The displayed source is the server's current state; a later change may differ from that receipt."
                    else "Current source metadata and retained evidence loaded. No execution or hosted transfer was authorized."
            }catch(error:CancellationException){throw error}
            catch(_:Exception){if(currentOwner===owner&&requestEpoch===token){report=null
                notice=if(mutation)"Change outcome unconfirmed. Read current source metadata or recent command history before another change. No mutation was retried."
                    else "Source data is unavailable, expired, deleted or the session changed. Read the current list or a known source again."
            }}finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null}}
        }
    }
    fun list(cursor:JSONObject?=null){val body=JSONObject().put("action","list").put("consent",false);if(cursor!=null)body.put("before",cursor);send(body)}
    fun read(kind:String,id:String)=send(JSONObject().put("action","read").put("source_kind",kind).put("source_id",id).put("consent",false))
    fun prepare(source:JSONObject,action:String){
        if(busy||actor==null||!source.getBoolean("editable")||recovery!=null||source.getInt("lifecycle_revision")==2147483647)return
        val command=JSONObject().put("action",action).put("source_kind",source.getString("source_kind")).put("source_id",source.getString("source_id"))
            .put("source_digest",source.getString("source_digest")).put("expected_revision",source.getInt("lifecycle_revision")).put("command_id",UUID.randomUUID().toString()).put("consent",true)
        if(action=="retention"){
            val valid=runCatching{val proposed=knowledgeLifecycleTime(expiry);!Regex("\\.[0-9]{7,}").containsMatchIn(expiry)&&source.getString("state")=="live"&&proposed.isAfter(Instant.now())&&
                !proposed.isAfter(knowledgeLifecycleTime(source.getString("retention_ceiling")))&&proposed!=knowledgeLifecycleTime(source.getString("expires_at"))}.getOrDefault(false)
            if(!valid){notice="Choose a different future expiry with its timezone, within this source's reported retention ceiling.";return}
            command.put("expires_at",expiry)
        }
        review=command;reviewedSource=source;consent=false
    }
    LaunchedEffect(owner){
        if(initialKind!=null&&initialID!=null){
            if(initialOrdinal!=null)send(JSONObject().put("action","citation").put("source_kind",initialKind).put("source_id",initialID).put("ordinal",initialOrdinal).put("consent",false))
            else read(initialKind,initialID)
        }else list()
    }
    val ready=!busy&&foreground
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),verticalArrangement=Arrangement.spacedBy(10.dp)){
        Text("Knowledge source lifecycle",style=MaterialTheme.typography.headlineSmall)
        OutlinedButton(onBack){Text("Back to knowledge")}
        Text("Read retained metadata, exact document citations and caller-scoped history. Lifecycle access remains governed by backend membership when new ingestion is disabled.")
        Button({pages=emptyList();before=null;list()},enabled=ready){Text("Read first page")}
        Row{FilterChip(kind=="document",{kind="document"},label={Text("Document")},enabled=ready);FilterChip(kind=="memory",{kind="memory"},label={Text("Memory")},enabled=ready)}
        OutlinedTextField(identifier,{identifier=it},enabled=ready,label={Text("Known source UUID")},modifier=Modifier.fillMaxWidth())
        OutlinedButton({read(kind,identifier)},enabled=ready&&identifier.isNotBlank()){Text("Read exact source")}
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        SelectionContainer{Text(notice)}
        actor?.let{SelectionContainer{Text("Actor $it · Workspace $workspace")}}
        recovery?.let{target->
            SelectionContainer{Text("Unconfirmed command ${target.getString("command_id")} · ${target.getString("source_kind")} ${target.getString("source_id")}")}
            Text("Read current metadata or recent command history before another change. This request is not retried automatically.")
            Button({read(target.getString("source_kind"),target.getString("source_id"))},enabled=ready){Text("Read affected source")}
            Button({before=null;pages=emptyList();list()},enabled=ready){Text("Read recent command history")}
        }
        report?.let{value->
            if(value.getString("action")=="list"){
                Text("Retained sources",style=MaterialTheme.typography.titleLarge)
                Text("At most 50 sources per page, newest first. Expired sources provide metadata only.")
                val rows=knowledgeLifecycleRows(value.getJSONArray("sources"));if(rows.isEmpty())Text("No visible retained sources on this page.")
                rows.forEach{source->
                    Text(source.getString("label")+" · "+source.getString("source_kind")+" · "+source.getString("state"))
                    SelectionContainer{Text(source.getString("source_id")+" · expires "+source.getString("expires_at"))}
                    OutlinedButton({read(source.getString("source_kind"),source.getString("source_id"))},enabled=ready){Text("Read metadata and lifecycle")}
                }
                if(pages.isNotEmpty())Button({before=pages.last();pages=pages.dropLast(1);list(before)},enabled=ready){Text("Previous page")}
                value.optJSONObject("next_cursor")?.let{cursor->Button({pages=pages+listOf(before);before=cursor;list(cursor)},enabled=ready){Text("Older sources")}}
            }
            val source=value.optJSONObject("source")
            if(source!=null){
                Text("Current source",style=MaterialTheme.typography.titleLarge)
                Text(source.getString("label")+" · "+source.getString("source_kind")+" · "+source.getString("state"))
                SelectionContainer{Text("Source ${source.getString("source_id")} · Author ${source.getString("author_id")}\nSource SHA-256 ${source.getString("source_digest")}")}
                Text("Revision ${source.getInt("lifecycle_revision")} · ${source.getString("visibility")} · ${source.getInt("chunk_count")} chunks")
                Text("Created ${source.getString("created_at")} · Expires ${source.getString("expires_at")}\nRetention ceiling ${source.getString("retention_ceiling")} · 90 days from creation")
                if(source.getString("state")=="expired")Text("Expired content cannot be cited or retained again. Metadata and an authorized deletion request remain available.")
                Button({read(source.getString("source_kind"),source.getString("source_id"))},enabled=ready){Text("Read current source again")}
                if(source.getString("source_kind")=="document"&&source.getString("state")=="live"){
                    OutlinedTextField(ordinal,{ordinal=it},enabled=ready,label={Text("Chunk ordinal (zero based)")})
                    Button({send(JSONObject().put("action","citation").put("source_kind","document").put("source_id",source.getString("source_id")).put("ordinal",ordinal.toInt()).put("consent",false))},
                        enabled=ready&&(ordinal.toIntOrNull()?.let{it in 0 until source.getInt("chunk_count")}?:false)){Text("Read and verify exact chunk")}
                    Text("Offsets count Unicode codepoints in the immutable normalized document. Citation access does not authorize inference or hosted context transfer.")
                }
                if(source.getBoolean("editable")&&recovery==null){
                    if(source.getString("state")=="live"){
                        OutlinedTextField(expiry,{expiry=it},enabled=ready,label={Text("New expiry with timezone")},modifier=Modifier.fillMaxWidth())
                        OutlinedButton({prepare(source,"retention")},enabled=ready){Text("Review retention change")}
                    }
                    OutlinedButton({prepare(source,"forget")},enabled=ready){Text("Review permanent original deletion")}
                    Text("Original deletion does not erase independently retained model or provider outputs. Their approved retention remains separate.")
                }
            }else if(value.getString("action")!="list")Text("No current source is returned. Any receipt below describes the accepted historical command, not an available source.")
            value.optJSONObject("citation")?.let{citation->
                Text("Verified retained citation",style=MaterialTheme.typography.titleLarge)
                SelectionContainer{Text(citation.getString("content"))}
                Text("Chunk ${citation.getInt("ordinal")} · Unicode codepoints [${citation.getInt("start_character")}, ${citation.getInt("end_character")}) · Expires ${citation.getString("expires_at")}")
                SelectionContainer{Text("Document revision ${citation.getString("revision")}\nContent SHA-256 ${citation.getString("content_digest")}")}
            }
            value.optJSONObject("receipt")?.let{receipt->
                Text(if(value.getBoolean("reused"))"Original receipt for this command ID confirmed." else "This exact command receipt is confirmed.")
                KnowledgeLifecycleJSON("Confirmed historical receipt",receipt)
            }
            Text("Recent caller history",style=MaterialTheme.typography.titleLarge)
            Text("Latest 50 content-free lifecycle receipts for this actor and workspace. This bounded history is not a complete archive.")
            knowledgeLifecycleRows(value.getJSONArray("history")).forEach{receipt->KnowledgeLifecycleJSON(receipt.getString("action")+" · "+receipt.getString("source_kind")+" · "+receipt.getString("created_at"),receipt)}
        }
        review?.let{command->reviewedSource?.let{source->
            Text("Confirm exact source change",style=MaterialTheme.typography.titleLarge)
            Text("Actor $actor · Workspace $workspace · ${source.getString("label")}")
            SelectionContainer{Text("Source ${source.getString("source_id")} · Revision ${source.getInt("lifecycle_revision")}\nSource SHA-256 ${source.getString("source_digest")}\nPrevious expiry ${source.getString("expires_at")}")}
            Text(if(command.getString("action")=="retention")"Set retention to "+command.getString("expires_at") else "Permanently delete this original document or memory and its source payload.")
            Row{Checkbox(consent,{consent=it},enabled=ready);Text("I confirm this exact source, revision and change")}
            Button({send(command)},enabled=ready&&consent&&recovery==null){Text("Confirm reviewed change")}
            TextButton({review=null;reviewedSource=null;consent=false},enabled=ready){Text("Keep current source")}
        }}
    }
}
@Composable
private fun KnowledgeLifecycleJSON(title:String,value:JSONObject){
    var open by remember(value.toString()){mutableStateOf(false)}
    TextButton({open=!open}){Text(if(open)"Hide $title" else title)}
    if(open)SelectionContainer{Text(value.toString(2),style=MaterialTheme.typography.bodySmall)}
}

package com.thinkframe.mobile

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.temporal.ChronoUnit

@Composable
fun AuditActivityPanel(api:NativeApi,workspace:Workspace,foreground:Boolean,onBack:()->Unit){
    val scope=rememberCoroutineScope();val resolver=LocalContext.current.contentResolver
    val owner=remember(api,workspace.id,workspace.role,workspace.organizationId){Any()};val currentOwner by rememberUpdatedState(owner)
    val inForeground by rememberUpdatedState(foreground)
    var request by remember(owner){mutableStateOf<Job?>(null)}
    var requestEpoch by remember(owner){mutableStateOf(Any())}
    var actor by remember(owner){mutableStateOf<String?>(null)}
    var mode by remember(owner){mutableStateOf("workspace")}
    var currentOnly by remember(owner){mutableStateOf(true)}
    var start by remember(owner){mutableStateOf(Instant.now().minusSeconds(7L*86400).truncatedTo(ChronoUnit.MILLIS).toString())}
    var end by remember(owner){mutableStateOf(Instant.now().truncatedTo(ChronoUnit.MILLIS).toString())}
    var category by remember(owner){mutableStateOf("")}
    var limit by remember(owner){mutableStateOf(25)}
    var report by remember(owner){mutableStateOf<NativeAuditPage?>(null)}
    var before by remember(owner){mutableStateOf<AuditCursor?>(null)}
    var stack by remember(owner){mutableStateOf<List<AuditCursor?>>(emptyList())}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var exportConsent by remember(owner){mutableStateOf(false)}
    var pendingExport by remember(owner){mutableStateOf<NativeAuditPage?>(null)}
    fun invalidate(){request?.cancel();request=null;requestEpoch=Any();busy=false;report=null;before=null;stack=emptyList();exportConsent=false}
    fun changed(){invalidate();pendingExport=null;notice="Filters changed. Read a new first page before paging or exporting."}
    DisposableEffect(owner){onDispose{request?.cancel();pendingExport=null}}
    LaunchedEffect(foreground){if(!foreground){invalidate();notice=if(pendingExport==null)"Read current audit activity after returning to the app." else "A local destination is being selected. Current access and the page will be checked again before writing."}}
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")){uri->
        val snapshot=pendingExport;pendingExport=null
        if(uri==null||snapshot==null){notice="Local export cancelled."}
        else{
            val token=Any();requestEpoch=token;busy=true
            request=scope.launch{
                try{
                    require(api.approvalIdentity()==snapshot.actor)
                    currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground)
                    val latest=api.auditActivity(workspace.id,snapshot.actor,snapshot.query)
                    currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&api.approvalIdentity()==snapshot.actor)
                    currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground)
                    report=latest;before=latest.query.before;stack=emptyList();actor=latest.actor
                    if(latest!=snapshot){notice="The current scope or page changed. Review the refreshed page, then explicitly export it again.";return@launch}
                    val bytes=latest.export()
                    withContext(Dispatchers.IO){currentCoroutineContext().ensureActive();requireNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(bytes)}}
                    if(currentOwner===owner&&requestEpoch===token)notice="The current authorized audit page was saved to the selected local destination."
                }catch(error:CancellationException){throw error}
                catch(_:Exception){if(currentOwner===owner&&requestEpoch===token){report=null;notice="Local export was not confirmed or access changed. Read current activity before trying another export."}}
                finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null}}
            }
        }
    }
    fun query(cursor:AuditCursor?)=AuditQuery(mode,if(mode=="organization")workspace.organizationId else null,
        if(mode=="organization"&&currentOnly)workspace.id else null,if(mode=="organization")start else null,
        if(mode=="organization")end else null,category.takeIf{it.isNotEmpty()},limit,cursor)
    fun read(cursor:AuditCursor?=null,history:List<AuditCursor?> = emptyList(),exporting:Boolean=false){
        if(busy||!foreground||workspace.role !in listOf("owner","admin"))return
        val previous=report;val command=if(exporting)previous?.query else query(cursor)
        if(command==null||exporting&&!exportConsent)return
        if(runCatching{command.validate(workspace.id)}.isFailure){notice="Use an exact time range of at most 31 days with timezones and a valid optional category prefix.";return}
        val token=Any();requestEpoch=token;val expectedActor=actor
        busy=true;exportConsent=false;pendingExport=null
        notice=if(exporting)"Rechecking current actor, authorized scope and the displayed page before local export…" else "Reading authorized audit activity…"
        request=scope.launch{
            try{
                val identity=api.approvalIdentity()
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&(expectedActor==null||expectedActor==identity))
                val value=api.auditActivity(workspace.id,identity,command)
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&api.approvalIdentity()==identity)
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground)
                actor=identity;report=value
                if(!exporting){before=cursor;stack=history}
                if(exporting){
                    if(previous!=value){notice="The current scope or page changed. Review the refreshed page, then explicitly export it again.";return@launch}
                    pendingExport=value;save.launch("thinkframe-audit-page.json")
                    notice="Current access and the displayed page were confirmed. Choose a local destination for this private JSON page."
                }else notice="Authorized content-free audit page loaded. Event timestamps and workspace IDs remain separate from model execution progress."
            }catch(error:CancellationException){throw error}
            catch(_:Exception){if(currentOwner===owner&&requestEpoch===token){report=null;pendingExport=null;notice="Audit activity is unavailable, disabled or no longer authorized for this session. Read a new first page after checking access."}}
            finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null}}
        }
    }
    LaunchedEffect(owner){read()}
    val ready=!busy&&foreground&&pendingExport==null
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),verticalArrangement=Arrangement.spacedBy(10.dp)){
        Text("Audit activity",style=MaterialTheme.typography.headlineSmall)
        OutlinedButton(onBack){Text("Back to workspace")}
        Text("Read content-free workspace or organization audit events. Current owner or administrator access is checked for every page. These controls never change access or authorize execution.")
        Row{
            FilterChip(mode=="workspace",{mode="workspace";changed()},label={Text("This workspace")},enabled=ready)
            if(workspace.organizationId!=null)FilterChip(mode=="organization",{mode="organization";changed()},label={Text("Organization")},enabled=ready)
        }
        if(mode=="organization"){
            Row{Checkbox(currentOnly,{currentOnly=it;changed()},enabled=ready);Text("Restrict organization activity to this workspace")}
            Text("Otherwise, include only current owner/admin workspaces in this organization, up to 100. Other workspaces remain outside the returned scope.")
            OutlinedTextField(start,{start=it;changed()},enabled=ready,label={Text("From timestamp, inclusive, with timezone")},modifier=Modifier.fillMaxWidth())
            OutlinedTextField(end,{end=it;changed()},enabled=ready,label={Text("To timestamp, exclusive, with timezone")},modifier=Modifier.fillMaxWidth())
            Text("Use a range of at most 31 days.")
        }
        OutlinedTextField(category,{category=it;changed()},enabled=ready,label={Text("Optional exact event category prefix")},modifier=Modifier.fillMaxWidth())
        Text("A category such as workspace or graph matches workspace.* or graph.* events.")
        Text("Events per page")
        Row{listOf(25,50,100).forEach{size->FilterChip(limit==size,{limit=size;changed()},label={Text(size.toString())},enabled=ready)}}
        Button({read()},enabled=ready){Text("Read new first page")}
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        SelectionContainer{Text(notice)}
        report?.let{value->
            Text("Confirmed read scope",style=MaterialTheme.typography.titleLarge)
            SelectionContainer{Text("Actor ${value.actor} · Anchor workspace ${value.workspace}\nVisible workspaces: ${value.scope.joinToString(", ")}")}
            Text("These identities describe the authenticated read context. They are not an execution receipt or a new authorization grant.")
            Text("Event page",style=MaterialTheme.typography.titleLarge)
            Text("At most ${value.query.limit} events. No audit payloads, invitation addresses, prompts or credentials are requested.")
            if(value.page.events.isEmpty())Text("No visible events match this query. An empty page does not establish that no historical activity exists.")
            value.page.events.forEach{event->
                Text(event.type+" · "+event.createdAt,style=MaterialTheme.typography.titleMedium)
                SelectionContainer{Text("Event ${event.id}\nWorkspace ${event.workspace}\nActor ${event.actor?:"not recorded"}")}
                HorizontalDivider()
            }
            if(stack.isNotEmpty())OutlinedButton({read(stack.last(),stack.dropLast(1))},enabled=ready){Text("Newer page")}
            value.page.next?.let{next->OutlinedButton({read(next,stack+listOf(before))},enabled=ready){Text("Older page")}}
            OutlinedButton({read(before,stack)},enabled=ready){Text("Refresh this exact page")}
            Text("Private local export",style=MaterialTheme.typography.titleLarge)
            Row{Checkbox(exportConsent,{exportConsent=it},enabled=ready);Text("Save this displayed event page locally")}
            Text("This export contains actor and workspace identifiers. It is one bounded page, not a complete audit archive. Scope and contents are read again before writing to the selected destination.")
            Button({read(before,stack,true)},enabled=ready&&exportConsent){Text("Recheck scope and export displayed JSON")}
        }
    }
}

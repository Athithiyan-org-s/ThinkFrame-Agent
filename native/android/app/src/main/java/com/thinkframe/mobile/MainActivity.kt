package com.thinkframe.mobile

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.CancellationException

class MainActivity : ComponentActivity() {
    private var foreground by mutableStateOf(false)
    override fun onStart(){super.onStart();foreground=true}
    override fun onStop(){foreground=false;super.onStop()}
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val api = NativeApi(applicationContext)
        setContent { MaterialTheme { Surface(modifier = Modifier.fillMaxSize()) { ThinkFrame(api,foreground) } } }
    }
}

@Composable
fun ThinkFrame(api: NativeApi,foreground:Boolean) {
    val context=LocalContext.current
    val scope = rememberCoroutineScope()
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var signedIn by remember { mutableStateOf(false) }
    var workspaces by remember { mutableStateOf(emptyList<Workspace>()) }
    var selected by remember { mutableStateOf<Workspace?>(null) }
    var prompt by remember { mutableStateOf("") }
    var answer by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var savedRuns by remember { mutableStateOf(false) }
    var gemini by remember { mutableStateOf(false) }
    var approvals by remember { mutableStateOf(false) }
    var routing by remember { mutableStateOf(false) }
    var media by remember { mutableStateOf(false) }
    var admin by remember { mutableStateOf(false) }
    var audit by remember { mutableStateOf(false) }
    var templates by remember { mutableStateOf(false) }
    var studios by remember { mutableStateOf(false) }
    var knowledge by remember { mutableStateOf(false) }
    var connectors by remember { mutableStateOf(false) }
    var training by remember { mutableStateOf(false) }
    var boards by remember { mutableStateOf(false) }
    var providers by remember { mutableStateOf(false) }
    var draftOpen by remember { mutableStateOf(false) }
    var liveID by remember { mutableStateOf<String?>(null) }
    var liveJob by remember { mutableStateOf<Job?>(null) }
    fun cancelLive(){liveID=null;liveJob?.cancel();liveJob=null;answer="";busy=false;message="Local stream cancelled. No automatic retry."}
    LaunchedEffect(foreground){if(!foreground&&liveID!=null)cancelLive()}

    suspend fun load() {
        busy = true
        try { workspaces = api.workspaces(); message = "" }
        catch (_: Exception) { workspaces = emptyList(); message = "Unable to load workspaces. Sign in again if the session expired." }
        finally { busy = false }
    }
    LaunchedEffect(Unit) {
        try { signedIn = api.restore(); if (signedIn) load() }
        catch (_: Exception) { message = "Unable to restore secure session." }
    }
    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("ThinkFrame", style = MaterialTheme.typography.headlineMedium)
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (message.isNotEmpty()) Text(message, style = MaterialTheme.typography.bodySmall)
        if (!signedIn) {
            Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
            OutlinedTextField(email, { email = it }, label = { Text("Email") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(password, { password = it }, label = { Text("Password") }, singleLine = true,
                visualTransformation = PasswordVisualTransformation(), modifier = Modifier.fillMaxWidth())
            Button(onClick = {
                scope.launch {
                    busy = true; message = ""
                    try { api.signIn(email, password); signedIn = true; load() }
                    catch (_: Exception) { message = "Sign-in unavailable. Check account and server configuration." }
                    finally { busy = false; password = "" }
                }
            }, enabled = !busy && email.isNotBlank() && password.isNotEmpty()) { Text("Sign in") }
            if(api.accountLink(true)!=null){
                listOf(true,false).forEach{ register->
                    TextButton({
                        try{
                            val url=checkNotNull(api.accountLink(register))
                            password=""
                            context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse(url))
                                .addCategory(android.content.Intent.CATEGORY_BROWSABLE))
                        }catch(_:Exception){message="Unable to open account page."}
                    },enabled=!busy){Text(if(register)"Create account" else "Reset password")}
                }
                Text("Complete email confirmation or recovery in your browser, then sign in here.")
            }
            }
        } else if (selected == null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button({ scope.launch { load() } }, enabled = !busy) { Text("Refresh") }
                OutlinedButton({
                    scope.launch {
                        busy = true
                        RunNotifications.clear(context)
                        try { api.signOut(); signedIn = false; selected = null; workspaces = emptyList(); answer = ""; prompt = ""; message = "Signed out on this device." }
                        catch (_: Exception) { message = "Secure sign-out unavailable." }
                        finally { busy = false }
                    }
                }, enabled = !busy) { Text("Sign out") }
            }
            SessionSecurity(api,foreground,busy)
            if (workspaces.isEmpty()) Text("No accessible workspaces.")
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(workspaces, key = { it.id }) { workspace ->
                    OutlinedButton({ selected = workspace; prompt = ""; answer = "" },
                        modifier = Modifier.fillMaxWidth(), enabled = !busy) { Text("${workspace.name} · ${workspace.role}") }
                }
            }
        } else if (draftOpen) {
            DraftPanel(api,checkNotNull(selected),{value->prompt=value;answer="";draftOpen=false}) { draftOpen=false }
        } else if (providers) {
            PersonalProviderScreen(api, checkNotNull(selected).id) { providers = false }
        } else if (routing) {
            ObjectiveRouting(api,checkNotNull(selected).id){routing=false}
        } else if (media) {
            PrivateMedia(api,checkNotNull(selected).id){media=false}
        } else if (admin) {
            Administration(api,checkNotNull(selected).id){admin=false}
        }else if(audit&&selected!=null){
            AuditActivityPanel(api,checkNotNull(selected),foreground){audit=false}
        } else if (templates) {
            Templates(api,checkNotNull(selected).id) { templates=false }
        } else if (studios) {
            StudioPanel(api,checkNotNull(selected).id) { studios=false }
        } else if (knowledge) {
            if(checkNotNull(selected).role=="viewer")KnowledgeLifecyclePanel(api,checkNotNull(selected).id,foreground,onBack={knowledge=false})
            else KnowledgePanel(api,checkNotNull(selected).id,foreground) { knowledge=false }
        } else if (connectors) {
            ConnectorsPanel(api,checkNotNull(selected),foreground,
                onGemini={connectors=false;gemini=true},onStudios={connectors=false;studios=true},onBack={connectors=false})
        } else if (training) {
            TrainingPanel(api,checkNotNull(selected),foreground){training=false}
        } else if (boards) {
            Boards(api,checkNotNull(selected).id,foreground) { boards=false }
        } else if (approvals) {
            ApprovalPanel(api,checkNotNull(selected)) { approvals=false }
        } else if (gemini) {
            GeminiPanel(api,checkNotNull(selected),foreground) { gemini=false }
        } else if (savedRuns) {
            LocalRunsPanel(api,checkNotNull(selected),foreground) { savedRuns = false }
        } else {
            val workspace = checkNotNull(selected)
            Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
            Text(workspace.name, style = MaterialTheme.typography.titleLarge)
            Text("Role: ${workspace.role}")
            OutlinedButton({ selected = null; prompt = ""; answer = "" }, enabled = !busy) { Text("Back to workspaces") }
            Text("New Chat · local",style=MaterialTheme.typography.titleMedium)
            Text("No hosted provider is used.")
            OutlinedTextField(prompt, { prompt = it }, label = { Text("Message") }, modifier = Modifier.fillMaxWidth(), minLines = 3, maxLines = 6,enabled=!busy)
            Button({
                scope.launch {
                    busy = true; answer = ""
                    try { answer = api.localChat(workspace.id, prompt) }
                    catch (_: Exception) { answer = "Local AI unavailable or access denied." }
                    finally { busy = false }
                }
            }, enabled = !busy && workspace.role != "viewer" && prompt.isNotBlank() && prompt.encodeToByteArray().size <= 4096) { Text("Send to local model") }
            Button({
                if(liveID==null&&!busy){
                    val id=java.util.UUID.randomUUID().toString()
                    val submitted=prompt
                    liveID=id;busy=true;answer="";message="Receiving live local text."
                    liveJob=scope.launch{
                        try{
                            val result=api.streamLocalChat(workspace.id,id,submitted){text->
                                if(liveID==id&&foreground)answer=text
                            }
                            if(liveID==id){
                                answer=result.text
                                message="Complete. "+result.outputTokens+" output tokens. No hosted provider charge."
                            }
                        }catch(e:CancellationException){throw e}
                        catch(_:Exception){
                            if(liveID==id){answer="";message="Local stream interrupted. No automatic retry."}
                        }finally{
                            if(liveID==id){liveID=null;liveJob=null;busy=false}
                        }
                    }
                }
            },enabled=foreground&&!busy&&workspace.role!="viewer"&&prompt.isNotBlank()&&prompt.encodeToByteArray().size<=4096){Text("Start live local response")}
            if(liveID!=null)OutlinedButton({cancelLive()}){Text("Cancel streaming")}
            if (answer.isNotEmpty()) SelectionContainer { Text(answer) }
            var expanded by remember(workspace.id) { mutableStateOf<String?>(null) }
            WorkspaceGroup("Chat and drafts",expanded,{expanded=it}) {
                OutlinedButton({ savedRuns = true }, enabled = !busy) { Text("Saved local AI and team runs") }
                OutlinedButton({ gemini = true }, enabled = !busy) { Text("Gemini connection and chat") }
                if(workspace.role!="viewer")OutlinedButton({draftOpen=true},enabled=!busy){Text("Private device draft")}
            }
            WorkspaceGroup("Objectives and automation",expanded,{expanded=it}) {
                if(workspace.role!="viewer") OutlinedButton({routing=true},enabled=!busy){Text("Objective routing")}
                if(workspace.role!="viewer") OutlinedButton({templates=true},enabled=!busy){Text("Agents and workflows")}
                if (workspace.kind=="organization") OutlinedButton({ approvals=true },enabled=!busy){Text("Organization approvals")}
            }
            WorkspaceGroup("Knowledge and creation",expanded,{expanded=it}) {
                if(workspace.kind=="organization" && workspace.role!="viewer") OutlinedButton({boards=true},enabled=!busy){Text("Projects")}
                OutlinedButton({knowledge=true},enabled=!busy){Text(if(workspace.role=="viewer")"Retained knowledge lifecycle" else "Knowledge and memory")}
                if(workspace.role!="viewer") OutlinedButton({studios=true},enabled=!busy){Text("Productivity studios")}
                if(workspace.role!="viewer") OutlinedButton({media=true},enabled=!busy){Text("Private media")}
            }
            WorkspaceGroup("Personal providers and connections",expanded,{expanded=it}) {
                OutlinedButton({providers=true},enabled=!busy){Text("Personal Providers & BYOK")}
                if(workspace.role!="viewer") OutlinedButton({connectors=true},enabled=!busy){Text("Integrations and connector activity")}
                if(workspace.role!="viewer") OutlinedButton({training=true},enabled=!busy){Text("My training requests and results")}
            }
            if(workspace.role in setOf("owner","admin")) {
                WorkspaceGroup("Workspace activity",expanded,{expanded=it}) {
                    if(workspace.role in setOf("owner","admin")) OutlinedButton({admin=true},enabled=!busy){Text("Usage and limits")}
                    if(workspace.role in setOf("owner","admin")) OutlinedButton({audit=true},enabled=!busy){Text("Workspace and organization audit activity")}
                }
            }
            }
        }
    }
}

@Composable
fun LocalRunsPanel(api: NativeApi,workspace: Workspace,foreground:Boolean,onBack: () -> Unit) {
    val scope=rememberCoroutineScope()
    var policy by remember(workspace.id) { mutableStateOf(LocalPolicy()) }
    var recipient by remember(workspace.id,policy){mutableStateOf("answer")}
    var tool by remember(workspace.id,policy,recipient){mutableStateOf("")}
    var collection by remember(workspace.id) { mutableStateOf("") }
    var documents by remember(workspace.id) { mutableStateOf(false) }
    var memories by remember(workspace.id) { mutableStateOf(false) }
    var history by remember(workspace.id) { mutableStateOf(emptyList<LocalRun>()) }
    var prompt by remember(workspace.id) { mutableStateOf("") }
    var team by remember(workspace.id) { mutableStateOf(false) }
    var parent by remember(workspace.id) { mutableStateOf<String?>(null) }
    var mixed by remember(workspace.id){mutableStateOf(false)}
    var mixedJSON by remember(workspace.id){mutableStateOf(LocalMixedPlan.example)}
    val mixedPlan=remember(mixedJSON,policy,mixed,team){if(mixed&&team)LocalMixedPlan.parse(mixedJSON,policy)else null}
    var consent by remember(workspace.id,prompt,team,policy,recipient,tool,mixed,mixedJSON){mutableStateOf(false)}
    var revokeTask by remember(workspace.id){mutableStateOf<String?>(null)}
    var pendingId by remember(workspace.id) { mutableStateOf(java.util.UUID.randomUUID().toString()) }
    var available by remember(workspace.id) { mutableStateOf(false) }
    var busy by remember(workspace.id) { mutableStateOf(false) }
    var notice by remember(workspace.id) { mutableStateOf("") }
    var remove by remember(workspace.id) { mutableStateOf<LocalRun?>(null) }
    var revoke by remember(workspace.id) { mutableStateOf<LocalRun?>(null) }
    var streamNotice by remember(workspace.id){mutableStateOf("")}
    var runAlerts by remember(workspace.id){mutableStateOf(false)}
    val notificationContext=LocalContext.current

    suspend fun reload() {
        busy=true;streamNotice=""
        try { history=api.localRuns(workspace.id); available=true; notice="" }
        catch (e:kotlinx.coroutines.CancellationException) { throw e }
        catch (_:Exception) { history=emptyList(); available=false; notice="Saved local AI unavailable or access denied." }
        finally { busy=false }
    }

    LaunchedEffect(workspace.id) { reload() }
    val watched=if(foreground&&!busy)history.firstOrNull{it.active} else null
    LaunchedEffect(workspace.id,watched?.id){
        val initial=watched?:return@LaunchedEffect
        streamNotice="Following saved run updates."
        try{
            repeat(6){
                if(!foreground||busy||history.none{it.id==initial.id&&it.active})return@LaunchedEffect
                api.watchLocalRun(workspace.id,initial){row->
                    if(foreground&&!busy){
                        val wasActive=history.any{it.id==row.id&&it.active}
                        history=history.map{if(it.id==row.id)row else it}
                        if(!row.active){
                            streamNotice="Run state updated: "+row.state
                            if(wasActive&&runAlerts)RunNotifications.post(notificationContext)
                        }
                    }
                }
                delay(500)
            }
            streamNotice="Live update window ended. Refresh to follow again."
        }catch(e:CancellationException){throw e}
        catch(_:SecurityException){history=emptyList();available=false;streamNotice="Run access unavailable. Refresh."}
        catch(_:Exception){streamNotice="Live updates unavailable. Refresh runs."}
    }
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp),modifier=Modifier.fillMaxWidth()) {
        item {
            OutlinedButton(onBack,enabled=!busy) { Text("Back") }
            Text("Local chat and team runs",style=MaterialTheme.typography.titleLarge)
            Text("Requires local model and local database. No hosted model calls.")
            OutlinedButton({scope.launch { reload() }},enabled=!busy) { Text("Refresh runs") }
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (notice.isNotEmpty()) Text(notice)
            if (streamNotice.isNotEmpty()) Text(streamNotice)
            RunNotificationControl(runAlerts){runAlerts=it}
            if (available && workspace.role!="viewer") {
                Row { Checkbox(team,{team=it;mixed=false;parent=null;pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy); Text("Adaptive local team") }
                if(team) {
                    Text("Allowed specialists")
                    LocalPolicy.specialties.forEach { role ->
                        Row {
                            Checkbox(role in policy.roles,{ checked ->
                                policy=policy.copy(roles=LocalPolicy.specialties.filter { if(it==role)checked else it in policy.roles })
                                pendingId=java.util.UUID.randomUUID().toString()
                            },enabled=!busy)
                            Text(role)
                        }
                    }
                    Text("Support tokens up to "+policy.supportTokens)
                    Slider(value=policy.supportTokens.toFloat(),valueRange=0f..768f,steps=11,enabled=!busy,onValueChange={
                        policy=policy.copy(supportTokens=it.toInt());pendingId=java.util.UUID.randomUUID().toString()
                    })
                    Row {
                        Checkbox(policy.parallelism==2,{ parallel ->
                            policy=policy.copy(parallelism=if(parallel)2 else 1)
                            pendingId=java.util.UUID.randomUUID().toString()
                        },enabled=!busy)
                        Text("Allow two independent specialists in parallel")
                    }
                    Text("Zero support tokens or no roles requests one direct answer.")
                    Row {
                        Checkbox(mixed,{mixed=it;tool="";pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy)
                        Text("Explicit model and tool graph")
                    }
                    if(mixed){
                        Text("Up to three ordered nodes. Tools inspect the exact original prompt. A final answer is added.")
                        OutlinedTextField(mixedJSON,{if(it.encodeToByteArray().size<=8192){mixedJSON=it;pendingId=java.util.UUID.randomUUID().toString()}},
                            label={Text("Explicit graph JSON")},modifier=Modifier.fillMaxWidth(),enabled=!busy,minLines=6)
                        if(mixedPlan==null)Text("Invalid graph or specialist policy.")
                    }else{
                    Text("One-time sandbox inspection of this prompt")
                    (listOf("answer")+policy.roles).forEach{ role->
                        FilterChip(recipient==role,{recipient=role;pendingId=java.util.UUID.randomUUID().toString()},
                            {Text(role)},enabled=!busy)
                    }
                    listOf("","text_stats","sha256","line_diff").forEach{ name->
                        FilterChip(tool==name,{tool=name;pendingId=java.util.UUID.randomUUID().toString()},
                            {Text(name.ifEmpty{"No tool access"})},enabled=!busy)
                    }
                    if(tool=="line_diff")Text("Separate two versions with a line containing --- revised ---")
                    Text("The first matching role can include findings in its answer. Retrieved content stays outside the inspection.")
                    }
                }
                if (parent!=null) {
                    Text("Continuing previous turn")
                    OutlinedButton({parent=null;pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy) { Text("Start new chat") }
                }
                if(parent==null){
                    Row { Checkbox(documents,{documents=it;pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy);Text("Retrieve visible documents") }
                    if(documents)OutlinedTextField(collection,{
                        if(it.length<=80){collection=it;pendingId=java.util.UUID.randomUUID().toString()}
                    },label={Text("Collection name (blank for all)")},enabled=!busy)
                    Row { Checkbox(memories,{memories=it;pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy);Text("Use visible memories") }
                    if(documents||memories)Text("Requires local semantic retrieval. Saved responses can retain excerpts after expiry.")
                }
                OutlinedTextField(prompt,{prompt=it;pendingId=java.util.UUID.randomUUID().toString()},label={Text("Message")},modifier=Modifier.fillMaxWidth(),enabled=!busy)
                if(team && (mixed||tool.isNotEmpty()))Row{
                    Checkbox(consent,{consent=it},enabled=!busy)
                    Text(if(mixed)"Authorize every listed tool once on this exact prompt, in the displayed graph." else "Allow "+recipient+" to use "+tool+" once on this prompt.")
                }
                Button({
                    scope.launch {
                        busy=true
                        try {
                            api.submitLocalRun(workspace.id,pendingId,prompt,if(team)"team" else "chat",parent,
                                parent==null&&documents,parent==null&&memories,collection.trim(),if(team)policy else null,
                                if(team&&!mixed&&tool.isNotEmpty()&&consent)LocalToolGrant(recipient,tool) else null,
                                if(team&&mixed&&consent)requireNotNull(mixedPlan) else null)
                            recipient="answer";tool="";consent=false
                            documents=false; memories=false; collection=""
                            prompt="";parent=null;pendingId=java.util.UUID.randomUUID().toString()
                            reload()
                        } catch(e:kotlinx.coroutines.CancellationException) { throw e }
                        catch(_:Exception) { notice="Run outcome unavailable. Refresh before retrying." }
                        finally { busy=false }
                    }
                },enabled=!busy&&(!team||(if(mixed)consent&&mixedPlan!=null else tool.isEmpty()||consent))&&prompt.isNotBlank()&&prompt.encodeToByteArray().size<=(if(team)2000 else 4000)) { Text("Queue local run") }
            }
        }
        items(history,key={it.id}) { run ->
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp),verticalArrangement=Arrangement.spacedBy(6.dp)) {
                    Text(run.mode+" · "+run.state,style=MaterialTheme.typography.titleMedium)
                    Text(run.prompt)
                    run.modelRoute?.let { SelectionContainer { Text("Bound model: "+it) } }
                    run.promptAccounting.forEach { line -> Text(line) }
                    run.grant?.let { g ->
                        Text(g.agent+" · "+g.tool+" · "+(if(run.toolRevoked!=null)"revoked" else run.toolState?:if(run.active)"available" else "unused"))
                        run.toolTask?.let{Text("Assignment: "+it)}
                        run.invocation?.let{Text(it)}
                        if(run.canRevokeTool) OutlinedButton({revokeTask=null;revoke=run},enabled=!busy){Text("Revoke unused permission")}
                    }
                    run.nodeTools.forEach{item->
                        Text(item.task+" · "+item.agent+" · "+item.tool+" · "+item.label)
                        Text("Payload "+item.digest+" · Expires "+item.expires)
                        item.invocation?.let{Text(it)}
                        if(run.active&&item.canRevoke)OutlinedButton({revokeTask=item.task;revoke=run},enabled=!busy){Text("Revoke "+item.task)}
                    }
                    run.answer?.let { SelectionContainer { Text(it) } }
                    run.citations.forEach { Text(it) }
                    if (run.answer == null) run.activity.forEach { step -> Text(step) }
                    if (run.agentRoles.size > 1) {
                        Text("Agent activity", style=MaterialTheme.typography.titleSmall)
                        run.agentRoles.forEach { role -> Text(role) }
                    }
                    if (run.incompleteTasks > 0) {
                        Text("Some specialist assignments could not be completed.")
                    }
                    run.error?.let { Text(it) }
                    if (run.active) {
                        OutlinedButton({
                            scope.launch {
                                busy=true
                                try { api.cancelLocalRun(workspace.id,run.id);reload() }
                                catch(e:kotlinx.coroutines.CancellationException) { throw e }
                                catch(_:Exception) { notice="Cancel outcome unavailable; refresh." }
                                finally {busy=false}
                            }
                        },enabled=!busy) { Text("Cancel run") }
                    } else {
                        if(run.mode=="chat"&&run.state=="succeeded") OutlinedButton({team=false;parent=run.id;pendingId=java.util.UUID.randomUUID().toString()},enabled=!busy) { Text("Continue from this turn") }
                        OutlinedButton({remove=run},enabled=!busy) { Text("Forget run") }
                    }
                }
            }
        }
    }
    revoke?.let { run ->
        AlertDialog(onDismissRequest={revoke=null},title={Text("Revoke unused tool permission?")},
            dismissButton={TextButton({revoke=null}){Text("Cancel")}},
            confirmButton={TextButton({val task=revokeTask;revokeTask=null;revoke=null;scope.launch {busy=true
                try{if(task==null)api.revokeLocalTool(workspace.id,run)else api.revokeLocalNodeTool(workspace.id,run,task);reload()}
                catch(e:kotlinx.coroutines.CancellationException){throw e}
                catch(_:Exception){notice="Revocation outcome unavailable; refresh."}
                finally{busy=false}
            }}){Text("Revoke")}})
    }
    remove?.let { run ->
        AlertDialog(onDismissRequest={remove=null},title={Text("Forget this local run?")},
            text={Text("Remove the saved prompt and result if no active run depends on it.")},
            dismissButton={TextButton({remove=null}){Text("Cancel")}},
            confirmButton={TextButton({
                remove=null
                scope.launch {
                    busy=true
                    try {api.forgetLocalRun(workspace.id,run.id);reload()}
                    catch(e:kotlinx.coroutines.CancellationException){throw e}
                    catch(_:Exception){notice="Forget outcome unavailable; refresh."}
                    finally{busy=false}
                }
            }){Text("Forget")}})
    }
}

@Composable
private fun WorkspaceGroup(title:String, selected:String?, onChange:(String?)->Unit, content:@Composable ()->Unit) {
    val open = selected==title
    TextButton(onClick={onChange(if(open)null else title)},modifier=Modifier.fillMaxWidth()){
        Text(title + if(open) "  −" else "  +")
    }
    if(open) content()
}

@Composable
private fun SessionSecurity(api:NativeApi,foreground:Boolean,parentBusy:Boolean){
    var open by remember {mutableStateOf(false)}
    TextButton({open=true},enabled=!parentBusy){Text("Session security")}
    if(!open || !foreground)return
    val scope=rememberCoroutineScope()
    var info by remember {mutableStateOf<Pair<String,List<String>>?>(null)}
    var code by remember {mutableStateOf("")}
    var selected by remember {mutableStateOf(0)}
    var revoke by remember {mutableStateOf(false)}
    var notice by remember {mutableStateOf("Loading authenticators…")}
    var pending by remember {mutableStateOf(false)}
    LaunchedEffect(api){
        try {
            val loaded=api.authenticators()
            info=loaded
            notice=if(loaded.second.isEmpty())"No verified authenticator on this account." else ""
        }catch(e:CancellationException){throw e}
        catch(_:Exception){notice="Cannot confirm your authenticators. Sign in again."}
    }
    AlertDialog(onDismissRequest={if(!pending)open=false},title={Text("Session security")},text={
        Column(Modifier.verticalScroll(rememberScrollState())){
            info?.second?.forEachIndexed {index,_ ->
                Row {
                    RadioButton(selected==index,{selected=index;code=""},enabled=!pending)
                    Text("Authenticator ${index+1}")
                }
            }
            if(info?.second?.isNotEmpty()==true){
                OutlinedTextField(code,{if(it.matches(Regex("[0-9]{0,6}")))code=it},
                    label={Text("Six-digit code")},singleLine=true,enabled=!pending,
                    visualTransformation=PasswordVisualTransformation())
                Row {
                    Checkbox(revoke,{revoke=it},enabled=!pending)
                    Text("Also sign out all other sessions, including Admin. Access tokens may remain valid until expiry.")
                }
            }
            if(notice.isNotEmpty())Text(notice)
        }
    },confirmButton={
        TextButton({
            val current=info ?: return@TextButton
            val value=code
            val others=revoke
            code="";pending=true;notice="Verifying…"
            scope.launch {
                try {
                    api.verifyAuthenticator(current.first,current.second[selected],value,others)
                    notice=if(others)"Verified. Other sessions cannot refresh." else "This session is verified at AAL2."
                }catch(e:CancellationException){throw e}
                catch(_:Exception){notice="Could not confirm the request. Check your session and use a fresh code."}
                finally{pending=false;revoke=false}
            }
        },enabled=!pending && code.length==6 && !parentBusy){Text("Verify")}
    },dismissButton={TextButton({open=false},enabled=!pending){Text("Close")}})
}

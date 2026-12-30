package com.thinkframe.mobile

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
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

private val connectorNames=linkedMapOf("github" to "GitHub","orcid" to "ORCID","crossref" to "Crossref","datacite" to "DataCite","gemini" to "Gemini")
private fun connectorLabel(value:String)=value.replace('_',' ')
private fun connectorBool(row:JSONObject,key:String)=requireNotNull(row.get(key) as? Boolean)
private fun connectorInt(row:JSONObject,key:String,min:Long=0,max:Long=2147483647):Long {
    val value=row.get(key);require(value is Int || value is Long)
    return (value as Number).toLong().also{require(it in min..max)}
}
private fun connectorText(row:JSONObject,key:String):String?=if(row.isNull(key))null else row.getString(key)
private fun connectorOptionalInt(row:JSONObject,key:String):Long?=if(row.isNull(key))null else connectorInt(row,key)
private fun connectorTime(value:String?){if(value!=null)OffsetDateTime.parse(value)}
private fun connectorRows(array:JSONArray,max:Int):List<JSONObject>{require(array.length()<=max);return List(array.length()){array.getJSONObject(it)}}
private fun connectorAllows(entry:JSONObject,operation:String)=connectorRows(entry.getJSONObject("definition").getJSONArray("management_actions"),8)
    .any{it.getString("operation")==operation && connectorBool(it,"operator_enabled")}

private fun boundConnectors(raw:String,workspace:String,actor:String,selected:String):JSONObject {
    val data=JSONObject(raw)
    require(data.getString("schema")=="thinkframe.connectors.v1" && data.getString("workspace_id")==workspace && data.getString("actor_id")==actor &&
        !connectorBool(data,"remote_probe_performed") && !connectorBool(data,"execution_authorized") &&
        data.getString("history_retention")=="server_audit_and_bounded_caller_journal")
    connectorTime(data.getString("observed_at"));connectorBool(data,"history_complete")
    val entries=connectorRows(data.getJSONArray("entries"),5)
    require(entries.map{it.getString("id")}==if(selected.isEmpty())connectorNames.keys.toList() else listOf(selected))
    entries.forEach{entry->
        val id=entry.getString("id");val connection=entry.getJSONObject("connection");val health=entry.getJSONObject("health")
        val sync=entry.getJSONObject("synchronization");val policy=entry.getJSONObject("policy");val definition=entry.getJSONObject("definition")
        require(!connectorBool(entry,"execution_authorized") && !connectorBool(policy,"execution_authorized") && connectorBool(policy,"new_exact_authorization_required") &&
            !connectorBool(definition,"operator_configuration_verified") && !connectorBool(definition,"runtime_availability_asserted") && definition.getString("name")==connectorNames[id])
        connectorBool(definition,"operator_enabled");connectorInt(connection,"revision");connectorOptionalInt(connection,"credential_revision")
        require(connection.getString("state") in listOf("disconnected","connected","reauthorization_required","pending_authorization","pending_verification","credential_verified","verification_expired","public_lookup") &&
            connection.getString("credential_kind") in listOf("oauth_token","api_key","none") && (connectorText(connection,"identity_label")?.length?:0)<=200)
        val scopes=connection.getJSONArray("granted_scopes");require(scopes.length()<=1)
        require(id!="github" || scopes.length()==0)
        require(id!="orcid" || scopes.length()==0 || scopes.getString(0)=="/authenticate")
        require(id !in listOf("orcid","crossref","datacite") || !connectorBool(connection,"credential_stored"))
        connectorBool(connection,"credential_stored");connectorBool(connection,"rotation_pending")
        connectorTime(connectorText(connection,"verification_expires_at"))
        require(connectorText(connection,"verification_outcome") in listOf(null,"verified","credential_rejected","model_unavailable","rate_limited","provider_unavailable"))
        require(health.getString("status") in listOf("unobserved","observed_success","credential_rejected","rate_limited","review_required","unavailable","unverified_report") &&
            health.getString("evidence_source") in listOf("server_profile_observation","server_public_works_observation","provider_health_ledger","caller_activity_journal","none") &&
            connectorText(health,"last_outcome") in listOf(null,"success","verified","credential_rejected","rate_limited","provider_unavailable","invalid_response","unknown_failure","review_credential","review_cost","requested","returned","rejected"))
        connectorTime(connectorText(health,"observed_at"));connectorTime(connectorText(health,"last_success_at"))
        connectorInt(health,"freshness_window_seconds",1,300);connectorBool(health,"observation_within_window")
        connectorBool(sync,"enabled");connectorBool(sync,"supported");connectorInt(sync,"failures",0,3);connectorOptionalInt(sync,"credential_revision")
        connectorTime(connectorText(sync,"next_due_at"));connectorTime(connectorText(sync,"lease_until"))
        require(id=="github" || !connectorBool(sync,"supported"));require(id=="gemini" || !connectorBool(policy,"strict_free_required"))
        connectorBool(policy,"strict_free_required");connectorBool(policy,"context_transfer_consent_required")
        if(!policy.isNull("credential_verification_authorizes_inference"))require(!connectorBool(policy,"credential_verification_authorizes_inference"))
        if(!policy.isNull("workspace_feature_allowed"))connectorBool(policy,"workspace_feature_allowed")
        val evidence=policy.getJSONArray("models_with_current_route_evidence");require(evidence.length()<=16)
        repeat(evidence.length()){require(evidence.getString(it).length<=200)}
        require(definition.getString("credential_scope").length in 1..320 &&
            definition.getString("authorization") in listOf("public_profile_oauth","authenticate_only_oauth","anonymous_exact_doi","user_owned_api_key") &&
            definition.getString("credential_refresh") in listOf("explicit_same_account_reauthorization","not_applicable_token_discarded","not_applicable_anonymous","explicit_api_key_replacement"))
        val capabilities=connectorRows(definition.getJSONArray("capabilities"),5);require(capabilities.isNotEmpty() && capabilities.distinctBy{it.getString("id")}.size==capabilities.size)
        capabilities.forEach{capability->
            require(Regex("^[a-z_]{1,80}$").matches(capability.getString("id")) && capability.getString("label").length in 1..100 &&
                capability.getString("boundary").length in 1..320 && !connectorBool(capability,"external_effect"))
            connectorBool(capability,"operator_enabled");connectorBool(capability,"automatic")
        }
        val allowed=when(id){"github"->listOf("status","start","reauthorize","sync","repositories","enable_sync","disable_sync","disconnect")
            "orcid"->listOf("status","start","works","disconnect");"gemini"->listOf("status","save","verify","disconnect");else->emptyList()}
        val path=if(id=="gemini")"/v1/workspaces/$workspace/gemini-connection" else "/v1/$id-profile"
        val actions=connectorRows(definition.getJSONArray("management_actions"),8)
        require(actions.distinctBy{it.getString("operation")}.size==actions.size)
        actions.forEach{action->
            val operation=action.getString("operation")
            val method=if(id=="gemini")mapOf("status" to "GET","save" to "PUT","verify" to "POST","disconnect" to "DELETE")[operation] else "POST"
            require(operation in allowed && action.getString("path")==path && action.getString("method")==method &&
                connectorBool(action,"revision_required")== (operation!="status") &&
                connectorBool(action,"credential_revision_required")== (operation=="reauthorize") &&
                connectorBool(action,"explicit_consent_required")== (operation=="reauthorize"))
            connectorBool(action,"remote_request");connectorBool(action,"operator_enabled")
        }
    }
    val history=connectorRows(data.getJSONArray("history"),50)
    require(history.distinctBy{it.getString("id")}.size==history.size)
    history.forEach{event->
        UUID.fromString(event.getString("id"));connectorTime(event.getString("created_at"))
        require(event.getString("connector_id") in connectorNames.keys && (selected.isEmpty() || event.getString("connector_id")==selected) &&
            !connectorBool(event,"execution_authorized") && Regex("^[a-z_]{1,80}$").matches(event.getString("event")) &&
            event.getString("evidence_source") in listOf("server_connection_audit","server_profile_observation","server_public_works_observation","models_list_verification","caller_activity_journal"))
        connectorText(event,"outcome")?.let{require(Regex("^[a-z_]{1,40}$").matches(it))}
        connectorOptionalInt(event,"connection_revision");connectorOptionalInt(event,"credential_revision")
        connectorText(event,"lease_id")?.let{UUID.fromString(it)}
        require(connectorText(event,"agent") in listOf(null,"answer","analyze","compose","outline","critique"))
    }
    return data
}

private fun boundConnectorProfile(raw:String,workspace:String,actor:String,id:String,operation:String):JSONObject {
    val value=JSONObject(raw)
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.isNull("authorize_url"))
    connectorInt(value,"revision")
    require((!value.isNull("repositories"))==(id=="github"&&operation=="repositories") && (!value.isNull("works"))==(id=="orcid"&&operation=="works"))
    if(id=="github"){
        connectorInt(value,"credential_revision");connectorBool(value,"auto_sync");connectorBool(value,"rotation_pending");connectorInt(value,"failures",0,3)
        require(value.getString("credential_state") in listOf("disconnected","present","rejected") &&
            connectorText(value,"last_outcome") in listOf(null,"success","credential_rejected","rate_limited","provider_unavailable","invalid_response","unknown_failure"))
        connectorText(value,"login")?.let{require(Regex("^[a-zA-Z0-9-]{1,39}$").matches(it))}
        if(!value.isNull("public_repos"))connectorInt(value,"public_repos",0,9007199254740991)
        listOf("synced_at","health_observed_at","last_success_at").forEach{connectorTime(connectorText(value,it))}
        require(value.isNull("researcher")&&value.isNull("next_cursor"))
        if(operation=="repositories"){
            require(Regex("^[a-f0-9]{64}$").matches(value.getString("snapshot")))
            connectorRows(value.getJSONArray("repositories"),5).forEach{repo->
                require(Regex("^[a-zA-Z0-9._-]{1,100}$").matches(repo.getString("name")) && (connectorText(repo,"language")?.length?:0)<=80)
                connectorInt(repo,"stars",0,9007199254740991);connectorInt(repo,"open_items",0,9007199254740991);connectorBool(repo,"archived");connectorTime(repo.getString("updated_at"))
            }
        }else require(value.isNull("snapshot"))
    }else{
        require(id=="orcid");connectorTime(connectorText(value,"linked_at"))
        connectorText(value,"researcher")?.let{require(Regex("^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$").matches(it))}
        connectorText(value,"next_cursor")?.let{require(operation=="works"&&it.length<=2048&&Regex("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]{43}$").matches(it))}
        if(operation=="works")connectorRows(value.getJSONArray("works"),10).forEach{work->require(work.getString("title").length<=240&&work.getString("doi").encodeToByteArray().size in 1..173)}
    }
    return value
}

private data class ConnectorDecision(val actor:String,val entry:JSONObject,val operation:String,val profile:JSONObject?,val secret:String?,val cursor:String?,val detail:String)

@Composable
fun ConnectorsPanel(api:NativeApi,workspace:Workspace,foreground:Boolean,onGemini:()->Unit,onStudios:()->Unit,onBack:()->Unit){
    val scope=rememberCoroutineScope();val context=LocalContext.current
    val owner=remember(api,workspace.id){Any()};val currentOwner by rememberUpdatedState(owner)
    var job by remember(owner){mutableStateOf<Job?>(null)}
    var registry by remember(owner){mutableStateOf<JSONObject?>(null)}
    var actor by remember(owner){mutableStateOf<String?>(null)}
    var selected by remember(owner){mutableStateOf("")}
    var offset by remember(owner){mutableStateOf(0)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var profile by remember(owner){mutableStateOf<JSONObject?>(null)}
    var profileConnector by remember(owner){mutableStateOf("")}
    var secret by remember(owner){mutableStateOf("")}
    var pending by remember(owner){mutableStateOf<ConnectorDecision?>(null)}
    var confirmed by remember(owner){mutableStateOf(false)}
    var generation by remember(owner){mutableStateOf(UUID.randomUUID())}
    fun discard(){pending=null;confirmed=false}
    fun invalidate(){generation=UUID.randomUUID();job?.cancel();job=null;registry=null;profile=null;actor=null;secret="";busy=false;discard()}
    DisposableEffect(owner){onDispose{job?.cancel()}}
    LaunchedEffect(foreground){if(!foreground)invalidate()}
    suspend fun current(user:String,ticket:UUID){currentCoroutineContext().ensureActive();require(currentOwner===owner&&generation==ticket&&api.approvalIdentity()==user);currentCoroutineContext().ensureActive();require(currentOwner===owner&&generation==ticket)}
    suspend fun refreshed(user:String,start:Int,ticket:UUID):JSONObject{
        current(user,ticket)
        val selection=selected
        val command=JSONObject().put("offset",start)
        if(selection.isNotEmpty())command.put("connector_id",selection)
        val result=boundConnectors(api.templateCommand(workspace.id,user,"connectors",command),workspace.id,user,selection)
        current(user,ticket);return result
    }
    fun load(start:Int){
        if(busy||!foreground)return
        busy=true;registry=null;profile=null;secret="";discard();notice=""
        val ticket=generation
        job=scope.launch{
            try{
                val user=api.approvalIdentity();require(actor==null||actor==user)
                val result=refreshed(user,start,ticket);registry=result;actor=user;offset=start
                notice="Saved connector state loaded. No provider request was made."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner&&generation==ticket){actor=null;registry=null;profile=null;notice="Connector state unavailable. Refresh after checking the current session."}}
            finally{if(currentOwner===owner&&generation==ticket){busy=false;job=null}}
        }
    }
    fun status(entry:JSONObject){
        val user=actor?:return;if(busy||!foreground)return
        busy=true;profile=null;secret="";discard()
        val id=entry.getString("id")
        val ticket=generation
        job=scope.launch{
            try{
                current(user,ticket)
                val value=boundConnectorProfile(api.templateCommand(workspace.id,user,id,JSONObject().put("operation","status")),workspace.id,user,id,"status")
                val latest=refreshed(user,offset,ticket);registry=latest
                require(connectorRows(latest.getJSONArray("entries"),5).first{it.getString("id")==id}.getJSONObject("connection").getInt("revision")==value.getInt("revision"))
                profile=value;profileConnector=id;notice="Current identity status confirmed. Public metadata requests require their own review."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner&&generation==ticket){profile=null;notice="Identity or revision changed. Read the current registry and status again."}}
            finally{if(currentOwner===owner&&generation==ticket){busy=false;job=null}}
        }
    }
    fun prepare(entry:JSONObject,operation:String,currentProfile:JSONObject?=null,cursor:String?=null){
        val user=actor?:return;val data=registry?:return;if(busy||!foreground)return
        try{
            val id=entry.getString("id");val connection=entry.getJSONObject("connection");val revision=connectorInt(connection,"revision",0,2147483646)
            require(connectorRows(data.getJSONArray("entries"),5).any{it.getString("id")==id&&connectorInt(it.getJSONObject("connection"),"revision")==revision} &&
                connectorAllows(entry,if(operation=="connect")"start" else operation))
            if(currentProfile!=null)require(currentProfile.getString("actor_id")==user&&currentProfile.getString("workspace_id")==workspace.id&&connectorInt(currentProfile,"revision")==revision)
            val explanations=mapOf(
                "connect" to "Open the approved browser review to link this public identity. Sign in there as this actor in this workspace. Opening the page creates no connection.",
                "reauthorize" to "Review same-account GitHub OAuth rotation in the approved browser. Both connection and credential revisions must match. Only the existing numeric GitHub identity may replace this token; no additional scopes are requested.",
                "repositories" to "Request at most five owned public repository metadata records from GitHub. This grants no agent access to the returned snapshot.",
                "sync" to "Use the stored GitHub credential to request this linked account's public profile once.",
                "enable_sync" to "Opt in to bounded hourly public-profile reads. Signed public push hints may wake these already authorized reads. Synchronization stops after three failures. No repository writes or agent execution are authorized.",
                "disable_sync" to "Withdraw automatic public-profile synchronization and its active lease. Keep the identity connection.",
                "works" to "Request one page of up to ten public DOI records from ORCID. A continuation is bound to this researcher and consumed once.",
                "save" to "Send the entered replacement key to the configured authenticated server for encrypted storage. The key is hidden in this review and cleared from the input. Existing verification is invalidated; inference is not authorized.",
                "verify" to "Contact the Gemini Models API to verify this exact saved credential. Model-list access establishes neither strict-free eligibility nor inference consent.",
                "disconnect" to "Revoke this workspace connection through the authoritative backend. Pending identity handoffs and stored provider credentials are revoked; audit and accounting follow existing retention."
            )
            val explanation=requireNotNull(explanations[operation]);val submittedSecret=if(operation=="save")secret else null
            if(submittedSecret!=null)require(submittedSecret.length in 16..4096&&submittedSecret.all{it.code in 33..126})
            secret="";confirmed=false
            val details=explanation+"\nActor: $user\nWorkspace: ${workspace.id}\nConnector: ${connectorNames[id]}\nIdentity: "+
                (connectorText(connection,"identity_label")?:"Not linked")+"\nConnection revision: $revision\nCredential revision: "+
                (connectorOptionalInt(connection,"credential_revision")?.toString()?:"Not applicable")+"\n"+entry.getJSONObject("definition").getString("credential_scope")
            pending=ConnectorDecision(user,JSONObject(entry.toString()),operation,currentProfile?.let{JSONObject(it.toString())},submittedSecret,cursor,details)
        }catch(_:Exception){discard();secret="";notice="The reviewed identity or revision is no longer available. Refresh before another decision."}
    }
    fun submit(decision:ConnectorDecision){
        if(busy||!foreground||!confirmed||actor!=decision.actor)return
        busy=true;discard();secret=""
        val ticket=generation
        job=scope.launch{
            var acknowledged=false
            try{
                current(decision.actor,ticket)
                val entry=decision.entry;val id=entry.getString("id");val connection=entry.getJSONObject("connection");val revision=connection.getInt("revision");val operation=decision.operation
                if(operation in listOf("connect","reauthorize")){
                    val url=api.connectorLink(workspace.id,decision.actor,id,operation,revision,
                        if(operation=="reauthorize")connection.getInt("credential_revision") else null)
                    current(decision.actor,ticket);registry=null;profile=null
                    context.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
                    notice="Complete the exact review in the approved browser, then return and refresh. Connection or rotation is not yet confirmed."
                    return@launch
                }
                if(id=="gemini"){
                    val value=when(operation){
                        "save"->api.saveGeminiConnection(workspace.id,revision,requireNotNull(decision.secret),decision.actor)
                        "verify"->api.verifyGeminiConnection(workspace.id,revision,decision.actor)
                        "disconnect"->api.disconnectGeminiConnection(workspace.id,revision,decision.actor)
                        else->error("Unsupported operation")
                    }
                    require(value.revision==revision+(if(operation=="verify")0 else 1))
                }else{
                    val command=JSONObject().put("operation",operation).put("revision",revision)
                    if(decision.cursor!=null)command.put("cursor",decision.cursor)
                    val value=boundConnectorProfile(api.templateCommand(workspace.id,decision.actor,id,command),workspace.id,decision.actor,id,operation)
                    val read=operation in listOf("repositories","works")
                    require(value.getInt("revision")==revision+(if(read)0 else 1))
                    if(operation=="disconnect")require(if(id=="github")value.getString("credential_state")=="disconnected"&&value.isNull("login") else value.isNull("researcher"))
                    else require(connectorText(value,if(id=="github")"login" else "researcher")==decision.profile?.let{connectorText(it,if(id=="github")"login" else "researcher")})
                    if(operation=="enable_sync")require(connectorBool(value,"auto_sync"))
                    if(operation=="disable_sync")require(!connectorBool(value,"auto_sync"))
                    current(decision.actor,ticket);profile=value;profileConnector=id
                }
                current(decision.actor,ticket);acknowledged=true
                val latest=refreshed(decision.actor,offset,ticket);registry=latest
                profile?.let{value->if(connectorRows(latest.getJSONArray("entries"),5).firstOrNull{it.getString("id")==profileConnector}?.getJSONObject("connection")?.getInt("revision")!=value.getInt("revision"))profile=null}
                notice="Server response confirmed for the reviewed operation. Current state and retained activity refreshed; no execution grant was created."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner&&generation==ticket){registry=null;profile=null;notice=if(acknowledged)"Operation response confirmed, but latest state is unavailable. Refresh before another action." else "Operation outcome unconfirmed. Refresh state and activity before another review. No automatic retry was sent."}}
            finally{if(currentOwner===owner&&generation==ticket){busy=false;job=null}}
        }
    }
    val ready=!busy&&foreground
    LazyColumn(Modifier.fillMaxWidth(),verticalArrangement=Arrangement.spacedBy(10.dp)){
        item{
            OutlinedButton(onBack,enabled=!busy){Text("Back")}
            Text("Integrations",style=MaterialTheme.typography.titleLarge)
            Text("Read saved connector state without contacting providers. Operator configuration, observed health and execution authorization are separate.")
            Text("Selected connector: "+(connectorNames[selected]?:"All supported connectors"))
            (listOf("" to "All supported connectors")+connectorNames.toList()).forEach{(id,name)->
                TextButton({invalidate();selected=id;offset=0},enabled=ready&&selected!=id){Text(name)}
            }
            Button({load(0)},enabled=ready){Text("Refresh connector registry")}
            if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
            if(notice.isNotEmpty())Text(notice)
            registry?.let{data->Text("Actor ${data.getString("actor_id")} · Workspace ${workspace.id}");Text("Snapshot observed ${data.getString("observed_at")}")}
            Text("Reading or connecting grants no agent execution, hosted context transfer or synchronization.")
        }
        registry?.let{data->
            items(connectorRows(data.getJSONArray("entries"),5),key={it.getString("id")}){entry->
                val id=entry.getString("id");val connection=entry.getJSONObject("connection");val definition=entry.getJSONObject("definition")
                val health=entry.getJSONObject("health");val sync=entry.getJSONObject("synchronization");val policy=entry.getJSONObject("policy")
                var expanded by remember(owner,id,data){mutableStateOf(false)}
                Column(verticalArrangement=Arrangement.spacedBy(6.dp)){
                    Text(definition.getString("name"),style=MaterialTheme.typography.titleMedium)
                    Text("Connection: "+connectorLabel(connection.getString("state")))
                    Text("Identity: "+(connectorText(connection,"identity_label")?:"Not linked"))
                    Text("Connection revision ${connection.getInt("revision")} · Credential revision "+(connectorOptionalInt(connection,"credential_revision")?.toString()?:"Not applicable"))
                    Text(definition.getString("credential_scope"))
                    Text("Credential lifecycle: "+connectorLabel(definition.getString("credential_refresh")))
                    Text(if(connectorBool(definition,"operator_enabled"))"Operator enabled; runtime availability has not been probed." else "New provider activity disabled by the operator.")
                    Text("Stored credential: "+(if(connectorBool(connection,"credential_stored"))"Yes" else "No")+" · Scopes: "+
                        (if(connection.getJSONArray("granted_scopes").length()==0)"No additional scopes" else connection.getJSONArray("granted_scopes").getString(0)))
                    if(connectorBool(connection,"rotation_pending"))Text("Credential rotation pending. Refresh after completing or cancelling the browser flow.")
                    TextButton({expanded=!expanded},enabled=ready){Text(if(expanded)"Hide health and capability details" else "Health, synchronization and capability details")}
                    if(expanded){
                        Text("Health: "+connectorLabel(health.getString("status"))+" · Evidence: "+connectorLabel(health.getString("evidence_source")))
                        Text("Last observation: "+(connectorText(health,"observed_at")?:"Unobserved"))
                        Text("Last success: "+(connectorText(health,"last_success_at")?:"Not reported"))
                        Text("Last outcome: "+(connectorText(health,"last_outcome")?.let(::connectorLabel)?:"Not reported"))
                        Text((if(connectorBool(health,"observation_within_window"))"Within" else "No observation within")+" the server's ${health.getInt("freshness_window_seconds")}-second observation window. No live availability is inferred.")
                        if(connectorBool(sync,"supported")){
                            Text("Automatic public-profile sync: "+if(connectorBool(sync,"enabled"))"Enabled" else "Disabled")
                            Text("Failures: ${sync.getInt("failures")} · Credential revision: "+(connectorOptionalInt(sync,"credential_revision")?.toString()?:"Not bound"))
                            Text("Next due: "+(connectorText(sync,"next_due_at")?:"Not scheduled"));Text("Lease until: "+(connectorText(sync,"lease_until")?:"No active lease reported"))
                        }else Text("Automatic synchronization is not supported for this connector.")
                        connectorRows(definition.getJSONArray("capabilities"),5).forEach{capability->
                            Text(capability.getString("label")+" · "+if(connectorBool(capability,"operator_enabled"))"Operator enabled" else "Operator disabled")
                            Text(capability.getString("boundary"))
                            if(connectorBool(capability,"automatic"))Text("Requires separately recorded opt-in and current server policy.")
                        }
                        Text("New exact execution authorization is required. No external action grant is included.")
                    }
                    if(id in listOf("github","orcid")){
                        OutlinedButton({status(entry)},enabled=ready){Text("Read current ${definition.getString("name")} status")}
                        if(connectorAllows(entry,"start")&&!connectorBool(connection,"credential_stored")&&(id=="github"||connection.isNull("identity_label")))
                            OutlinedButton({prepare(entry,"connect")},enabled=ready){Text("Review browser connection")}
                        if(id=="github"&&connectorAllows(entry,"reauthorize")&&connectorBool(connection,"credential_stored")&&!connection.isNull("credential_revision"))
                            OutlinedButton({prepare(entry,"reauthorize")},enabled=ready){Text("Review same-account credential rotation")}
                        profile?.takeIf{profileConnector==id&&it.getInt("revision")==connection.getInt("revision")}?.let{value->
                            Text("Current public identity: "+(connectorText(value,if(id=="github")"login" else "researcher")?:"Not linked"))
                            if(id=="github"&&!value.isNull("login")){
                                Text("Public repositories: "+(connectorOptionalInt(value,"public_repos")?.toString()?:"Not reported"))
                                if(connectorAllows(entry,"repositories"))OutlinedButton({prepare(entry,"repositories",value)},enabled=ready){Text("Review public repository request")}
                                if(connectorAllows(entry,"sync")&&value.getString("credential_state")=="present"&&!connectorBool(value,"rotation_pending"))
                                    OutlinedButton({prepare(entry,"sync",value)},enabled=ready){Text("Review public-profile refresh")}
                                if(connectorBool(value,"auto_sync"))OutlinedButton({prepare(entry,"disable_sync",value)},enabled=ready){Text("Review synchronization withdrawal")}
                                else if(connectorAllows(entry,"enable_sync")&&value.getString("credential_state")=="present"&&!connectorBool(value,"rotation_pending"))
                                    OutlinedButton({prepare(entry,"enable_sync",value)},enabled=ready){Text("Review hourly public-profile synchronization")}
                            }
                            if(id=="orcid"&&!value.isNull("researcher")&&connectorAllows(entry,"works")){
                                OutlinedButton({prepare(entry,"works",value)},enabled=ready){Text("Review first public DOI works page")}
                                connectorText(value,"next_cursor")?.let{cursor->OutlinedButton({prepare(entry,"works",value,cursor)},enabled=ready){Text("Review next public DOI works page")}}
                            }
                            if(connection.getString("state")!="disconnected"&&connectorAllows(entry,"disconnect"))OutlinedButton({prepare(entry,"disconnect",value)},enabled=ready){Text("Review identity disconnection")}
                            value.optJSONArray("repositories")?.let{rows->
                                if(rows.length()==0)Text("No public repository metadata returned.")
                                connectorRows(rows,5).forEach{repo->Text(repo.getString("name")+" · "+(connectorText(repo,"language")?:"Language not reported"));Text("${repo.getLong("stars")} stars · ${repo.getLong("open_items")} open items · ${repo.getString("updated_at")}")}
                                SelectionContainer{Text("Public metadata snapshot "+value.getString("snapshot"))}
                            }
                            value.optJSONArray("works")?.let{rows->
                                if(rows.length()==0)Text(if(value.isNull("next_cursor"))"No supported public DOI records returned." else "No supported DOI records on this page; another page is available.")
                                connectorRows(rows,10).forEach{work->SelectionContainer{Text(work.getString("title")+"\n"+work.getString("doi"))}}
                            }
                        }
                    }
                    if(id=="gemini"){
                        Text("Strict-free eligibility, hosted transfer consent, inference authorization, token counts, quotas and actual usage remain independent.")
                        Text("Workspace inference feature: "+if(policy.isNull("workspace_feature_allowed"))"Not reported" else if(connectorBool(policy,"workspace_feature_allowed"))"Allowed by additional policy" else "Restricted by additional policy")
                        val models=policy.getJSONArray("models_with_current_route_evidence")
                        Text("Models with current route evidence: "+if(models.length()==0)"None reported" else List(models.length()){models.getString(it)}.joinToString(", "))
                        Text("This evidence and model-list verification do not authorize inference.")
                        if(workspace.role!="viewer"){
                            if(connectorAllows(entry,"save")){
                                OutlinedTextField(secret,{secret=it;discard()},enabled=ready,label={Text("Replacement Gemini API key")},visualTransformation=PasswordVisualTransformation(),singleLine=true)
                                OutlinedButton({prepare(entry,"save")},enabled=ready&&secret.length in 16..4096&&secret.all{it.code in 33..126}){Text("Review encrypted key replacement")}
                            }
                            if(connectorBool(connection,"credential_stored")&&connectorAllows(entry,"verify"))OutlinedButton({prepare(entry,"verify")},enabled=ready){Text("Review Models API verification")}
                            if(connection.getString("state")!="disconnected"&&connectorAllows(entry,"disconnect"))OutlinedButton({prepare(entry,"disconnect")},enabled=ready){Text("Review key disconnection")}
                        }
                        TextButton(onGemini,enabled=ready){Text("Gemini connection and conversations")}
                    }
                    if(id in listOf("crossref","datacite")){
                        Text("Anonymous exact DOI lookup is requested with an explicitly reviewed answer or analyze operation in Research Studio. No account connection is created.")
                        TextButton(onStudios,enabled=ready){Text("Open productivity studios")}
                    }
                }
            }
            item{
                Text("Retained connector activity",style=MaterialTheme.typography.titleMedium)
                Text("Server audit and a bounded caller journal. An empty page does not establish that no earlier activity occurred.")
                val history=connectorRows(data.getJSONArray("history"),50)
                if(history.isEmpty())Text("No retained activity on this page.")
                history.forEach{event->
                    Text(event.getString("connector_id")+" · "+connectorLabel(event.getString("event"))+" · "+event.getString("created_at"))
                    Text("Evidence: "+connectorLabel(event.getString("evidence_source"))+" · Outcome: "+(connectorText(event,"outcome")?:"Not reported"))
                    Text("Connection revision "+(connectorOptionalInt(event,"connection_revision")?.toString()?:"Not reported")+" · Credential revision "+(connectorOptionalInt(event,"credential_revision")?.toString()?:"Not reported"))
                    connectorText(event,"lease_id")?.let{Text("Lease $it")};connectorText(event,"agent")?.let{Text("Agent $it")}
                }
                if(offset>0)OutlinedButton({load(maxOf(0,offset-50))},enabled=ready){Text("Newer activity")}
                if(!connectorBool(data,"history_complete")&&offset<=29950)OutlinedButton({load(offset+50)},enabled=ready){Text("Older retained activity")}
                Text(if(connectorBool(data,"history_complete"))"End of the retained selection." else "Additional retained activity may be available.")
            }
        }
        pending?.let{decision->item{
            Text("Confirm exact connector operation",style=MaterialTheme.typography.titleMedium)
            SelectionContainer{Text(decision.detail)}
            Row{Checkbox(confirmed,{confirmed=it},enabled=ready);Text("I approve the displayed operation for this exact identity and revision")}
            Button({submit(decision)},enabled=ready&&confirmed){Text(if(decision.operation in listOf("connect","reauthorize"))"Continue to the approved browser review" else "Submit confirmed operation")}
            TextButton({discard();secret=""},enabled=ready){Text("Discard review")}
        }}
    }
}

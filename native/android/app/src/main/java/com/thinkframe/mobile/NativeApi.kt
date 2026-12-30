package com.thinkframe.mobile

import android.content.Context
import android.util.JsonReader
import android.util.JsonToken
import java.io.StringReader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.io.ByteArrayOutputStream
import java.io.BufferedInputStream
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.URL
import java.util.UUID
import javax.net.ssl.HttpsURLConnection

// Check before JSONObject can overwrite duplicate fields or coerce invalid input.
internal fun checkedJson(text: String): String {
    fun string(value: String): String {
        value.encodeToByteArray(throwOnInvalidSequence = true)
        return value
    }
    JsonReader(StringReader(text)).use { reader ->
        fun read(depth: Int) {
            require(depth <= 128)
            when (reader.peek()) {
                JsonToken.BEGIN_OBJECT -> {
                    reader.beginObject()
                    val names = mutableSetOf<String>()
                    while (reader.hasNext()) {
                        require(names.add(string(reader.nextName())))
                        read(depth + 1)
                    }
                    reader.endObject()
                }
                JsonToken.BEGIN_ARRAY -> {
                    reader.beginArray()
                    while (reader.hasNext()) read(depth + 1)
                    reader.endArray()
                }
                JsonToken.NUMBER -> require(reader.nextDouble().isFinite())
                JsonToken.STRING -> string(reader.nextString())
                JsonToken.BOOLEAN -> reader.nextBoolean()
                JsonToken.NULL -> reader.nextNull()
                else -> throw IllegalArgumentException("Invalid JSON receipt")
            }
        }
        read(0)
        require(reader.peek() == JsonToken.END_DOCUMENT)
    }
    return text
}

class APIConflictException : Exception()

internal fun validateTableProfile(profile: JSONObject) {
    require(profile.length()==2)
    val rows=profile.get("rows") as Int
    val columns=profile.getJSONArray("columns")
    require(rows in 1..250 && columns.length() in 1..12)
    val names=mutableSetOf<String>()
    val decimal=Regex("-?[0-9]{1,12}(?:[.][0-9]{1,8})?")
    for(index in 0 until columns.length()) {
        val column=columns.getJSONObject(index)
        val name=column.get("name") as String
        require(name.isNotEmpty() && name.trim()==name && name.toByteArray().size<=40 &&
            name.none { it.isISOControl() } && names.add(name))
        val counts=listOf("missing","numeric","other").map { column.get(it) as Int }
        require(counts.all { it in 0..rows } && counts.sum()==rows)
        for(key in listOf("minimum","maximum","mean")) {
            if(counts[1]==0) require(column.isNull(key))
            else require(decimal.matches(column.get(key) as String))
        }
    }
}

val knowledgeTextTypes=listOf("text/plain","text/markdown","text/csv","application/json")
val previewFormats=mapOf("image/png" to "png","application/pdf" to "pdf",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document" to "docx",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" to "xlsx",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation" to "pptx",
    "application/vnd.oasis.opendocument.spreadsheet" to "ods",
    "application/vnd.oasis.opendocument.presentation" to "odp",
    "application/vnd.oasis.opendocument.text" to "odt")

data class Workspace(val id: String, val name: String, val role: String, val kind: String = "",val organizationId:String?=null)
data class LocalCompletion(val text:String,val outputTokens:Int)

data class LocalPolicy(
    val roles:List<String> = specialties,
    val supportTokens:Int = 768,
    val parallelism:Int = 2
) {
    companion object { val specialties = listOf("analyze","outline","compose","critique") }
    init {
        require(roles.distinct()==roles && roles.all { it in specialties } && supportTokens in 0..768 && parallelism in 1..2)
    }
    fun encode()=JSONObject().put("roles",JSONArray(roles)).put("support_tokens",supportTokens).put("parallelism",parallelism)
}

data class LocalToolGrant(val agent:String,val tool:String){
    init {
        require((agent=="answer"||agent in LocalPolicy.specialties)&&tool in listOf("text_stats","sha256","line_diff"))
    }
}

data class LocalMixedNode(val id:String,val role:String,val after:List<String>,
    val objective:String?=null,val agent:String?=null,val tool:String?=null,val consent:Boolean?=null){
    fun encode()=JSONObject().put("id",id).put("role",role).put("after",JSONArray(after)).apply {
        objective?.let{put("objective",it)};agent?.let{put("agent",it)};tool?.let{put("tool",it)};consent?.let{put("consent",it)}
    }
}
data class LocalMixedPlan(val tasks:List<LocalMixedNode>){
    fun encode()=JSONObject().put("explicit",true).put("tasks",JSONArray(tasks.map{it.encode()}))
    fun valid(policy:LocalPolicy?):Boolean{
        if(policy==null || tasks.size !in 1..3 || tasks.none{it.role=="tool"} ||
            tasks.count{it.role!="tool"}>policy.supportTokens)return false
        val seen=mutableSetOf<String>()
        for(node in tasks){
            if(!node.id.matches(Regex("[a-z][a-z0-9_-]{0,23}")) || node.id in setOf("plan","answer") ||
                node.id in seen || node.after.size>2 || node.after.distinct().size!=node.after.size ||
                !seen.containsAll(node.after))return false
            if(node.role=="tool"){
                if(node.objective!=null || node.consent!=true || (node.agent!="answer" && (node.agent==null || node.agent !in policy.roles)) ||
                    node.tool !in listOf("text_stats","sha256","line_diff"))return false
            }else if(node.role !in policy.roles || node.objective.isNullOrBlank() || node.objective.codePointCount(0,node.objective.length)>220 ||
                node.agent!=null || node.tool!=null || node.consent!=null)return false
            seen.add(node.id)
        }
        return true
    }
    companion object{
        const val example="""{"explicit":true,"tasks":[{"id":"inspect","role":"tool","agent":"analyze","tool":"text_stats","after":[],"consent":true},{"id":"review","role":"analyze","objective":"Explain the inspection results","after":["inspect"]},{"id":"digest","role":"tool","agent":"answer","tool":"sha256","after":["review"],"consent":true}]}"""
        fun decode(raw:JSONObject):LocalMixedPlan{
            require(raw.keys().asSequence().toSet()==setOf("explicit","tasks") && raw.get("explicit")==true)
            val tasks=raw.getJSONArray("tasks")
            require(tasks.length() in 1..3)
            return LocalMixedPlan(List(tasks.length()){i->
                val row=tasks.getJSONObject(i)
                val role=row.get("role") as String
                val after=row.getJSONArray("after")
                require(after.length()<=2)
                val deps=List(after.length()){after.get(it) as String}
                if(role=="tool"){
                    require(row.keys().asSequence().toSet()==setOf("id","role","after","agent","tool","consent") && row.get("consent")==true)
                    LocalMixedNode(row.get("id") as String,role,deps,agent=row.get("agent") as String,tool=row.get("tool") as String,consent=true)
                }else{
                    require(row.keys().asSequence().toSet()==setOf("id","role","after","objective"))
                    LocalMixedNode(row.get("id") as String,role,deps,objective=row.get("objective") as String)
                }
            })
        }
        fun parse(text:String,policy:LocalPolicy):LocalMixedPlan? = try {
            require(text.encodeToByteArray().size<=8192)
            decode(JSONObject(checkedJson(text))).takeIf{it.valid(policy)}
        }catch(_:Exception){null}
    }
}
data class LocalNodeToolActivity(val task:String,val agent:String,val tool:String,val digest:String,
    val expires:String,val state:String,val invocation:String?,val dispatched:String?,val revoked:String?){
    val canRevoke:Boolean get()=state in setOf("available","requested") && dispatched==null && revoked==null
    val label:String get()=if(state=="requested"&&dispatched!=null)"outcome unresolved" else state
}
data class LocalRun(val id: String,val mode: String,val state: String,val prompt: String,val answer: String?,val error: String?,val actor: String, val agentRoles: List<String>, val incompleteTasks: Int, val activity: List<String> = emptyList(), val citations: List<String> = emptyList(),
    val grant:LocalToolGrant?=null,val toolState:String?=null,val invocation:String?=null,
    val toolTask:String?=null,val toolDigest:String?=null,val toolDispatched:String?=null,val toolRevoked:String?=null,val explicitPlan:LocalMixedPlan?=null,val nodeTools:List<LocalNodeToolActivity> = emptyList(),val modelRoute:String?=null,
    val promptAccounting:List<String> = emptyList()) {
    val canRevokeTool:Boolean get()=active && grant!=null && toolRevoked==null && toolDispatched==null && (invocation==null || (toolTask!=null && toolState=="requested"))
    val active: Boolean get() = state == "queued" || state == "running"
}

data class PendingRequest(val sources:List<String>,val role:String,val model:String,val prompt:String,val maximum:Int,val digest:String,val id:String?=null)
data class SiblingBatch(val revision:Int,val children:List<PendingRequest>)
data class ObjectiveTokenBudget(val inputLimit:Int,val totalLimit:Int,val inputReserved:Int,val totalReserved:Int,
    val inputCharged:Int,val totalCharged:Int,val verifiedInput:Int,val verifiedTotal:Int,val reservations:Int,val unsettled:Int,val withinLimit:Boolean){
    init{
        require(inputLimit in 1..3999996 && totalLimit in 2..4001280 && totalLimit-inputLimit in 1..1280 &&
            inputReserved in 1..4000000 && totalReserved in 2..4000000 && inputReserved<=totalReserved &&
            inputCharged in 0..inputReserved && totalCharged in 0..totalReserved && inputCharged<=totalCharged &&
            verifiedInput in 0..inputCharged && verifiedTotal in 0..totalCharged && verifiedInput<=verifiedTotal &&
            reservations in 1..4 && unsettled in 0..reservations &&
            withinLimit==(inputCharged<=inputLimit && totalCharged<=totalLimit))
    }
}
data class ObjectiveBudget(val limit:Int,val reserved:Int,val released:Int,val supportLimit:Int,val supportReserved:Int)
data class RetainedObjectiveEntry(val id:String,val node:String,val state:String,val answerState:String,val expires:String,val receipt:String?,val output:Int?)
data class RetainedObjective(val root:String,val workspace:String,val actor:String,val rootStatus:String,val entries:List<RetainedObjectiveEntry>){
    val deletable:Boolean get()=entries.all{it.state in setOf("succeeded","failed","cancelled") && it.answerState!="accounting_pending"}
}
data class GeminiObjective(val root:String,val task:String,val state:String,val steps:List<Pair<String,GeminiRun>>,val next:PendingRequest?,
    val localJob:String?,val localOutcome:String?,val reason:String?,val budget:ObjectiveBudget?=null,val siblings:SiblingBatch?=null,val tokenBudget:ObjectiveTokenBudget?=null)
data class GeminiConnection(val state: String, val revision: Int, val model: String?)
data class GeminiAlternative(val model:String, val inputBound:Int, val digest:String, val timing:String)
data class GeminiRun(val id: String, val state: String, val prompt: String, val model: String,
    val maxOutput: Int, val answerState: String, val answer: String?, val outputTokens: Int?, val error: String?,val actor: String,
    val totalTokens:Int?=null, val queueMs:Long?=null, val timing:String?=null,val receipt:String?=null) {
    val active: Boolean get() = state == "queued" || state == "running"
}

class NativeApi(context: Context) {
    private val store = SecureSession(context.applicationContext)
    private val drafts=DeviceDraftStore(context.applicationContext)
    private var unlockedDraft:DraftScope?=null
    private val mutex = Mutex()
    private var session: Session? = null

    private fun endpoint(origin: String, path: String, query: String? = null): URL {
        val uri = URI(origin)
        require(uri.scheme == "https" && uri.host != null && uri.userInfo == null &&
            (uri.path.isNullOrEmpty() || uri.path == "/") && uri.query == null && uri.fragment == null)
        return URI("https", null, uri.host, uri.port, path, query, null).toURL()
    }
    fun integrationLink():String?=runCatching{
        endpoint(BuildConfig.BROWSER_ORIGIN,"/app/integrations").toExternalForm()
    }.getOrNull()

    suspend fun connectorLink(workspace:String,actor:String,connector:String,intent:String,revision:Int,credentialRevision:Int?):String {
        require(approvalIdentity()==actor && connector in listOf("github","orcid") && intent in listOf("connect","reauthorize") &&
            revision in 0 until Int.MAX_VALUE &&
            (intent!="reauthorize" || connector=="github" && credentialRevision!=null && credentialRevision in 0 until Int.MAX_VALUE) &&
            (intent!="connect" || credentialRevision==null))
        val fields=linkedMapOf("connector" to connector,"intent" to intent,"workspace_id" to UUID.fromString(workspace).toString(),
            "actor_id" to UUID.fromString(actor).toString(),"revision" to revision.toString())
        if(credentialRevision!=null)fields["credential_revision"]=credentialRevision.toString()
        return endpoint(BuildConfig.BROWSER_ORIGIN,"/app/integrations",fields.entries.joinToString("&"){it.key+"="+it.value}).toExternalForm()
    }

    fun accountLink(register:Boolean):String?=runCatching{
        endpoint(BuildConfig.BROWSER_ORIGIN,if(register)"/signup" else "/forgot-password").toExternalForm()
    }.getOrNull()

    private fun publicKey(): String = BuildConfig.SUPABASE_PUBLIC_KEY.also {
        require(it.startsWith("sb_publishable_") && it.length in 16..512)
    }
    private fun request(url: URL, method: String = "GET", bearer: String? = null,
                        key: String? = null, body: JSONObject? = null,
                        totalDeadlineMillis:Int?=null,
                        connection:HttpsURLConnection=url.openConnection() as HttpsURLConnection,
                        cancelled:()->Boolean={false}): String {
        val deadline=totalDeadlineMillis?.let{System.nanoTime()+it.toLong()*1_000_000L}
        val timer=totalDeadlineMillis?.let{
            java.util.concurrent.Executors.newSingleThreadScheduledExecutor { action ->
                Thread(action,"thinkframe-context-deadline").apply{isDaemon=true}
            }
        }
        fun remaining() {
            if(cancelled())throw CancellationException("Request cancelled")
            deadline?.let{
                val nanos=it-System.nanoTime()
                if(nanos<=0)throw java.net.SocketTimeoutException("Context request deadline exceeded")
                connection.readTimeout=((nanos+999_999L)/1_000_000L).coerceAtMost(totalDeadlineMillis!!.toLong()).toInt()
            }
        }
        try {
            if(totalDeadlineMillis!=null){
                require(totalDeadlineMillis in setOf(80_000,100_000))
                timer!!.schedule(Runnable{connection.disconnect()},totalDeadlineMillis.toLong(),java.util.concurrent.TimeUnit.MILLISECONDS)
            }
            connection.requestMethod = method
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 5000
            connection.readTimeout = 75000
            connection.useCaches = false
            connection.setRequestProperty("Accept", "application/json")
            bearer?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            key?.let { connection.setRequestProperty("apikey", it) }
            remaining()
            if (body != null) {
                connection.doOutput = true
                val json = body.toString()
                // Keep standard base64 within the copy endpoint's encoded byte ceiling.
                val bytes = (if (url.path=="/v1/chat/copies") json.replace("\\/","/") else json).encodeToByteArray()
                connection.setRequestProperty("Content-Type", "application/json")
                connection.setFixedLengthStreamingMode(bytes.size)
                connection.outputStream.use { it.write(bytes) }
            }
            remaining()
            val status=connection.responseCode
            if(status==409)throw APIConflictException()
            require(status in 200..299)
            return connection.inputStream.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    remaining()
                    val n = input.read(buffer)
                    if (n < 0) break
                    require(output.size() + n <= 2 * 1024 * 1024)
                    output.write(buffer, 0, n)
                }
                remaining()
                val text = output.toByteArray().decodeToString(throwOnInvalidSequence = true)
                if (status == 204 && text.isEmpty()) text else checkedJson(text)
            }
        } finally { timer?.shutdownNow(); connection.disconnect() }
    }
    private suspend fun contextPost(path:String,bearer:String,body:JSONObject):String {
        val operation=body.optString("operation")
        val deadline=when{
            path=="/v1/autonomous/model-route" || path=="/v1/autonomous/model-dispatch" || path=="/v1/autonomous/model-prepare" ||
                path=="/v1/autonomous/model-transition" -> 25_000
            path=="/v1/local/runs" && operation=="submit" && body.opt("use_documents")==true -> 100_000
            path=="/v1/intelligence/objectives" && operation=="source_options" &&
                body.optJSONObject("discovery")?.opt("confirmed")==true &&
                body.getJSONObject("discovery").optString("method") in setOf("vector","hybrid") -> 80_000
            path=="/v1/knowledge" && operation=="search" && body.optString("method") in setOf("vector","hybrid") -> 80_000
            path=="/v1/gemini/chats" && operation in setOf("context_preview","context_submit") &&
                body.optString("method") in setOf("vector","hybrid") && (body.opt("document_query") as? String)?.isNotBlank()==true -> 80_000
            else -> null
        }
        val url=endpoint(BuildConfig.API_ORIGIN,path)
        if(deadline==null)return request(url,"POST",bearer,body=body)
        // The mutex-owning caller keeps this bearer fixed. Cancellation closes
        // the connection; neither cancellation nor deadline expiry retries a POST.
        return coroutineScope {
            val connection=url.openConnection() as HttpsURLConnection
            val cancelled=java.util.concurrent.atomic.AtomicBoolean(false)
            suspendCancellableCoroutine<String>{ continuation->
                continuation.invokeOnCancellation{
                    cancelled.set(true)
                    connection.disconnect()
                }
                launch(Dispatchers.IO){
                    try {
                        currentCoroutineContext().ensureActive()
                        val value=request(url,"POST",bearer,body=body,totalDeadlineMillis=deadline,
                            connection=connection,cancelled=cancelled::get)
                        if(continuation.isActive)continuation.resumeWith(Result.success(value))
                    }catch(error:Exception){
                        if(continuation.isActive)continuation.resumeWith(Result.failure(error))
                    }finally{connection.disconnect()}
                }
            }
        }
    }
    private fun token(grant: String, body: JSONObject) {
        val result = JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN, "/auth/v1/token",
            "grant_type=$grant"), "POST", key = publicKey(), body = body))
        saveTokens(result)
    }
    private fun saveTokens(result:JSONObject) {
        val access = result.getString("access_token")
        val refresh = result.getString("refresh_token")
        val seconds = result.getInt("expires_in")
        require(seconds in 1..86400 && listOf(access, refresh).all {
            it.length in 1..16384 && it.all { ch -> ch.code in 33..126 }
        })
        val next = Session(access, refresh, System.currentTimeMillis() + seconds * 1000L)
        store.save(next)
        session = next
    }
    private fun access(): String {
        val old = checkNotNull(session)
        if (old.expiresAt - System.currentTimeMillis() <= 60000) {
            try { token("refresh_token", JSONObject().put("refresh_token", old.refresh)) }
            catch (error: Exception) { session = null; store.clear(); throw error }
        }
        return checkNotNull(session).access
    }
    suspend fun restore(): Boolean = withContext(Dispatchers.IO) {
        mutex.withLock { session = store.load(); session != null }
    }
    suspend fun signIn(email: String, password: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            unlockedDraft=null
            require(email.length in 1..320 && password.length in 1..1024)
            token("password", JSONObject().put("email", email).put("password", password))
        }
    }
    private fun authenticatorInfo(bearer:String):Pair<String,List<String>> {
        val user=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
            bearer=bearer,key=publicKey()))
        val id=java.util.UUID.fromString(user.getString("id")).toString()
        require(!user.isNull("email_confirmed_at") && !user.optBoolean("is_anonymous"))
        val factors=user.optJSONArray("factors") ?: org.json.JSONArray()
        val ids=(0 until factors.length()).map { factors.getJSONObject(it) }
            .filter { it.getString("factor_type")=="totp" && it.getString("status")=="verified" }
            .map { java.util.UUID.fromString(it.getString("id")).toString() }
        return id to ids
    }
    suspend fun authenticators()=withContext(Dispatchers.IO){
        mutex.withLock { authenticatorInfo(access()) }
    }
    suspend fun verifyAuthenticator(actor:String,factor:String,code:String,revokeOthers:Boolean)=withContext(Dispatchers.IO){
        mutex.withLock {
            require(code.matches(Regex("[0-9]{6}")))
            val bearer=access()
            val info=authenticatorInfo(bearer)
            require(actor==info.first && factor in info.second)
            val path="/auth/v1/factors/$factor"
            val challenge=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"$path/challenge"),
                "POST",bearer,publicKey(),body=JSONObject()))
            val body=JSONObject().put("challenge_id",challenge.getString("id")).put("code",code)
            val result=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"$path/verify"),
                "POST",bearer,publicKey(),body=body))
            val next=result.getString("access_token")
            val confirmed=authenticatorInfo(next)
            require(confirmed.first==actor && factor in confirmed.second)
            val payload=android.util.Base64.decode(next.split('.')[1],android.util.Base64.URL_SAFE)
            val claims=JSONObject(payload.decodeToString(throwOnInvalidSequence=true))
            require(claims.getString("sub")==actor && claims.getString("aal")=="aal2")
            saveTokens(result)
            if(revokeOthers) request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/logout","scope=others"),
                "POST",next,publicKey())
            Unit
        }
    }
    suspend fun workspaces(): List<Workspace> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val rows = JSONObject(request(endpoint(BuildConfig.API_ORIGIN, "/v1/workspaces"),
                bearer = access())).getJSONArray("workspaces")
            require(rows.length() <= 1000)
            val seen = mutableSetOf<String>()
            (0 until rows.length()).map { index ->
                val row = rows.getJSONObject(index)
                val id = UUID.fromString(row.getString("workspace_id")).toString()
                require(seen.add(id) && row.getString("status") == "active")
                val workspace = row.optJSONObject("workspaces")
                require(workspace == null || UUID.fromString(workspace.getString("id")).toString() == id)
                val organization=if(workspace==null||workspace.isNull("organization_id"))null else workspace.getString("organization_id").also{require(UUID.fromString(it).toString()==it)}
                Workspace(id, workspace?.getString("name") ?: "Workspace", row.getString("role"),workspace?.optString("kind") ?: "",organization)
            }
        }
    }
    internal suspend fun auditActivity(workspace:String,actor:String,query:AuditQuery):NativeAuditPage=withContext(Dispatchers.IO){
        query.validate(workspace)
        mutex.withLock{
            val bearer=access()
            require(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")==actor)
            currentCoroutineContext().ensureActive()
            val membershipURL=endpoint(BuildConfig.API_ORIGIN,"/v1/workspaces")
            val scope=auditAuthorizedScope(request(membershipURL,bearer=bearer),workspace,query)
            currentCoroutineContext().ensureActive()
            val path=if(query.scope=="organization")"/v1/organizations/"+checkNotNull(query.organization)+"/activity" else "/v1/workspaces/$workspace/activity"
            val parameters=query.parameters().entries.joinToString("&"){it.key+"="+java.net.URLEncoder.encode(it.value,"UTF-8")}
            val url=URI(endpoint(BuildConfig.API_ORIGIN,path).toExternalForm()+"?"+parameters).toURL()
            val page=confirmedAuditPage(request(url,bearer=bearer),scope,query)
            currentCoroutineContext().ensureActive()
            require(auditAuthorizedScope(request(membershipURL,bearer=bearer),workspace,query)==scope)
            currentCoroutineContext().ensureActive()
            NativeAuditPage(actor,workspace,query.organization,query,scope,page)
        }
    }
    suspend fun localChat(workspace: String, prompt: String): String = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(prompt.isNotBlank() && prompt.encodeToByteArray().size <= 4096)
            val body = JSONObject().put("workspace_id", UUID.fromString(workspace).toString())
                .put("max_output_tokens", 256).put("messages", JSONArray().put(
                    JSONObject().put("role", "user").put("content", prompt)))
            val reply = JSONObject(request(endpoint(BuildConfig.API_ORIGIN, "/v1/local/chat"),
                "POST", access(), body = body))
            require(reply.getString("cost_status") == "local_no_provider_charge")
            reply.getString("text").also { require(it.encodeToByteArray().size <= 32768) }
        }
    }
    private suspend fun localRunRequest(workspace: String, body: JSONObject): String {
        body.put("workspace_id", UUID.fromString(workspace).toString())
        return contextPost("/v1/local/runs",access(),body)
    }
    suspend fun transferEvidence(workspace:String,rows:List<GeminiRun>,goal:String,id:String,
                                 preview:EvidencePreview?):EvidencePreview=withContext(Dispatchers.IO){
        mutex.withLock{
            require(rows.size in 1..3 && rows.all{it.answerState=="available"&&it.actor==rows.first().actor})
            val body=JSONObject().put("operation",if(preview==null)"evidence_preview" else "released_evidence")
                .put("id",id).put("sources",JSONArray(rows.map{it.id})).put("objective",goal).put("consent",preview!=null)
            if(preview!=null)body.put("digest",preview.digest)
            val result=JSONObject(localRunRequest(workspace,body))
            require(result.getString("actor_id")==rows.first().actor && result.getString("id")==id &&
                result.getString("workspace_id")==workspace)
            if(preview!=null){
                val job=decodeLocalRun(result,workspace)
                require(job.mode=="team" && job.prompt==preview.prompt)
                preview
            }else{
                val prompt=result.getString("prompt")
                val digest=result.getString("digest")
                val info=JSONObject(prompt)
                val sources=info.getJSONArray("sources")
                require(digest.matches(Regex("[0-9a-f]{64}"))&&info.getString("objective")==goal&&sources.length()==rows.size)
                rows.forEachIndexed{ index,row->
                    val item=sources.getJSONObject(index)
                    val excerpt=item.getString("excerpt")
                    require(item.getString("id")==row.id && item.getString("model")==row.model &&
                        excerpt.isNotBlank() && row.answer.orEmpty().startsWith(excerpt))
                }
                EvidencePreview(id,prompt,digest)
            }
        }
    }

    suspend fun transferRetainedEvidence(workspace:String,group:RetainedObjective,ids:List<String>,goal:String,id:String,
                                         preview:EvidencePreview?):EvidencePreview=withContext(Dispatchers.IO){
        mutex.withLock{
            val eligible=group.entries.filter{it.answerState=="available"&&it.receipt!=null}.associateBy{it.id}
            require(group.workspace==workspace&&ids.size in 1..3&&ids.distinct().size==ids.size&&ids.all{it in eligible})
            val body=JSONObject().put("operation",if(preview==null)"evidence_preview" else "released_evidence")
                .put("id",id).put("sources",JSONArray(ids)).put("recovery_root",group.root)
                .put("objective",goal).put("consent",preview!=null)
            if(preview!=null)body.put("digest",preview.digest)
            val result=JSONObject(localRunRequest(workspace,body))
            require(result.getString("actor_id")==group.actor&&result.getString("id")==id&&result.getString("workspace_id")==workspace)
            if(preview!=null){
                val job=decodeLocalRun(result,workspace)
                require(job.mode=="team"&&job.prompt==preview.prompt)
                preview
            }else{
                val prompt=result.getString("prompt")
                val digest=result.getString("digest")
                val info=JSONObject(prompt)
                val sources=info.getJSONArray("sources")
                require(digest.matches(Regex("[0-9a-f]{64}"))&&info.getString("objective")==goal&&
                    info.getString("recovery_root")==group.root&&sources.length()==ids.size)
                ids.forEachIndexed{index,sourceId->
                    val item=sources.getJSONObject(index)
                    require(item.getString("id")==sourceId&&item.getString("receipt_id")==eligible.getValue(sourceId).receipt&&
                        item.getString("excerpt").isNotBlank())
                }
                EvidencePreview(id,prompt,digest)
            }
        }
    }

    private fun promptBudget(budget: JSONObject, run: String, runState: String): List<String> {
        fun JSONObject.count(field: String) = get(field) as? Int ?: error("Invalid token count")
        var measuredTotal = 0
        var heldTotal = 0
        var confirmed = 0
        var pending = 0
        var unresolved = false
        fun remaining(kind: String, ceiling: Int): Int {
            val limit = budget.count(kind+"_limit")
            val reserved = budget.count(kind+"_reserved")
            require(limit in 1..ceiling && reserved in 0..limit &&
                budget.count(kind+"_remaining") == limit-reserved)
            return limit-reserved
        }
        val input = remaining("input",65536)
        val output = remaining("output",5120)
        val lines = mutableListOf("Shared tokens remaining · $input input · $output output")
        val nodes = budget.getJSONArray("nodes")
        val names = mutableSetOf<String>()
        require(nodes.length()<=16)
        for (index in 0 until nodes.length()) {
            val item = nodes.getJSONObject(index)
            val name = item.getString("node")
            val state = item.getString("state")
            val held = item.count("output_tokens")
            val measured = item.count("input_tokens")
            require(item.getString("run_id")==run && names.add(name) && held in 1..512 &&
                measured in 1..4096 && (state=="settled")==(!item.isNull("actual_output_tokens")))
            require(name.matches(Regex("[a-z][a-z0-9_-]{0,23}")) &&
                state in setOf("reserved","published","preflight","dispatched","settled","uncertain"))
            measuredTotal += measured
            heldTotal += held
            if (state=="dispatched" || state=="uncertain") unresolved = true
            var line = "$name · $state · $measured input reserved · $held output reserved"
            if (state=="settled") {
                val used = item.count("actual_output_tokens")
                require(used in 1..held)
                confirmed += used
                line += " · $used output used"
            } else pending += held
            if (!item.isNull("blocked_reason")) line += " · "+item.getString("blocked_reason")
            lines.add(line)
        }
        require(measuredTotal <= budget.count("input_reserved") && heldTotal <= budget.count("output_reserved"))
        if (nodes.length()>0) lines.add(1, "This run · $confirmed output tokens confirmed · $pending reserved without a final count")
        if (unresolved && runState !in setOf("queued","running")) lines.add(2, "Some model calls have no confirmed usage. Review the steps before retrying.")
        return lines
    }

    private fun decodeLocalRun(row: JSONObject, workspace: String): LocalRun {
        val id=UUID.fromString(row.getString("id")).toString()
        require(row.getString("resource_id")==id && row.getString("workspace_id")==workspace && row.getString("kind")=="local_chat")
        val mode=row.getString("mode")
        val state=row.getString("state")
        val prompt=row.getString("prompt")
        require(mode in setOf("chat","team") && state in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
        require(prompt.encodeToByteArray().size<=4000)
        val result=row.optJSONObject("result")
        require((state=="succeeded")==(result!=null))
        val answer=result?.let {
            require(it.getString("cost_status")=="local_no_provider_charge")
            it.getString("text").also { text -> require(text.encodeToByteArray().size<=12000) }
        }
        val roles = result?.optJSONArray("steps")?.let { steps ->
            require(steps.length() in 1..4)
            List(steps.length()) { index -> steps.getJSONObject(index).getString("role") }
        } ?: emptyList()
        val incomplete = result?.optJSONArray("incomplete_tasks")?.length() ?: 0
        require(incomplete in 0..3)
        val activity = row.optJSONArray("activity")?.let { tasks ->
            require(tasks.length() in 1..4)
            val seen = mutableSetOf<String>()
            List(tasks.length()) { index ->
                val item = tasks.getJSONObject(index)
                val key = item.getString("id")
                val role = item.getString("role")
                val phase = item.getString("state")
                require(key.matches(Regex("[a-z][a-z0-9_-]{0,23}")) && seen.add(key))
                require(index != tasks.length() - 1 || key == "answer")
                require(role in setOf("chat","draft","review","finalize","analyze","outline","critique","compose","tool"))
                require(phase in setOf("pending","running","completed","incomplete","skipped"))
                "$key · $role · $phase"
            }
        } ?: emptyList()
        val citations = row.optJSONArray("knowledge_refs")?.let { refs ->
            require(refs.length() in 1..6)
            List(refs.length()) { index ->
                val ref = refs.getJSONObject(index)
                val source = UUID.fromString(ref.getString("id")).toString()
                when(ref.getString("kind")) {
                    "memory" -> "Memory · $source"
                    "document" -> {
                        val revision = ref.getString("revision")
                        val ordinal = ref.getInt("ordinal")
                        require(revision.matches(Regex("[a-f0-9]{64}")) && ordinal in 0..511)
                        "Document · $source · excerpt $ordinal · $revision"
                    }
                    else -> error("Invalid reference")
                }
            }
        } ?: emptyList()
        val grant=row.optJSONObject("grant")?.let{LocalToolGrant(it.getString("agent"),it.getString("tool"))}
        val toolState=if(row.isNull("tool_state"))null else row.getString("tool_state")
        val invocation=if(row.isNull("tool_invocation"))null else UUID.fromString(row.getString("tool_invocation")).toString()
        require((toolState==null)==(invocation==null) && (grant==null || mode=="team") &&
            (toolState==null || grant!=null && toolState in listOf("requested","returned","rejected")))
        fun optionalToolField(key:String)=if(row.isNull(key))null else row.getString(key)
        val toolTask=optionalToolField("tool_task_id")
        val toolDigest=optionalToolField("tool_payload_digest")
        val toolDispatched=optionalToolField("tool_dispatched_at")
        val toolRevoked=optionalToolField("tool_revoked_at")
        require((toolTask==null)==(toolDigest==null) && (toolTask==null||toolTask.matches(Regex("[a-z][a-z0-9_-]{0,23}"))) &&
            (toolDigest==null||toolDigest.matches(Regex("[a-f0-9]{64}"))) && (toolDispatched==null||toolTask!=null) && (toolRevoked==null||grant!=null))
        val explicitPlan=row.optJSONObject("explicit_plan")?.let{LocalMixedPlan.decode(it)}
        val nodeTools=row.optJSONArray("node_tool_activity")?.let{items->
            require(items.length() in 1..3)
            List(items.length()){index->
                val item=items.getJSONObject(index)
                fun optional(key:String)=if(item.isNull(key))null else item.getString(key)
                LocalNodeToolActivity(item.getString("task_id"),item.getString("agent"),item.getString("tool"),
                    item.getString("payload_digest"),item.getString("expires_at"),item.getString("state"),
                    optional("invocation_id")?.let{UUID.fromString(it).toString()},optional("dispatched_at"),optional("revoked_at"))
            }
        }?:emptyList()
        if(explicitPlan!=null){
            val actualPolicy=row.getJSONObject("policy")
            val policyRoles=actualPolicy.getJSONArray("roles")
            require(policyRoles.length()<=4)
            val policy=LocalPolicy(List(policyRoles.length()){policyRoles.getString(it)},actualPolicy.getInt("support_tokens"),actualPolicy.getInt("parallelism"))
            require(mode=="team" && grant==null && row.isNull("parent_id") && explicitPlan.valid(policy))
            val tools=explicitPlan.tasks.filter{it.role=="tool"}
            val digest=java.security.MessageDigest.getInstance("SHA-256").digest(prompt.encodeToByteArray()).joinToString(""){"%02x".format(it.toInt() and 255)}
            require(tools.size==nodeTools.size && tools.zip(nodeTools).all{(node,item)->
                node.id==item.task && node.agent==item.agent && node.tool==item.tool && item.digest==digest &&
                item.state in setOf("available","requested","returned","rejected","revoked","expired") &&
                (item.state !in setOf("requested","returned","rejected")||item.invocation!=null) &&
                (item.dispatched==null||item.invocation!=null) && ((item.state=="revoked")== (item.revoked!=null)) &&
                (item.revoked==null||item.dispatched==null) && (item.state!="returned"||item.dispatched!=null)
            })
            result?.let{res->
                require(res.getBoolean("explicit"))
                val steps=res.getJSONArray("steps")
                for(index in 0 until steps.length()){
                    val step=steps.getJSONObject(index)
                    if(step.getString("role")=="tool")require(nodeTools.any{it.task==step.getString("task_id") &&
                        it.tool==step.getString("tool") && it.invocation==step.getString("invocation_id") && it.state=="returned"})
                }
            }
        }else require(nodeTools.isEmpty() && result?.optBoolean("explicit")!=true)
        return LocalRun(
            id, mode, state, prompt, answer,
            row.optString("error_code").takeUnless { it == "null" || it.isEmpty() },
            UUID.fromString(row.getString("actor_id")).toString(), roles, incomplete, activity, citations, grant, toolState, invocation, toolTask, toolDigest, toolDispatched, toolRevoked, explicitPlan, nodeTools, row.optJSONObject("model_route")?.let { route ->
                val alias=route.getString("alias")
                when(route.getString("mode")){
                    "legacy" -> require(alias=="thinkframe-local" && route.length()==2)
                    "registered" -> {
                        val engine=route.getString("engine")
                        val artifact=route.getString("artifact_digest")
                        val device=route.getString("device")
                        val identity=route.getString("device_identity")
                        require(route.length()==9 && engine in setOf("llama.cpp","transformers") &&
                            artifact.matches(Regex("[0-9a-f]{64}")) && route.getString("inventory_digest").matches(Regex("[0-9a-f]{64}")) &&
                            route.getString("revision").matches(Regex("[a-zA-Z0-9._-]{1,80}")) &&
                            route.getInt("max_output") in row.getInt("max_output")..512 &&
                            ((device=="cpu" && identity=="cpu") || (device=="cuda" && identity.matches(Regex("GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")) &&
                                identity!="GPU-00000000-0000-0000-0000-000000000000")) &&
                            alias=="thinkframe-local-"+artifact+"-"+(if(engine=="llama.cpp")"llama" else "transformers")+"-"+identity)
                    }
                    else -> error("Invalid model route")
                }
                alias
            },
            row.optJSONObject("prompt_accounting")?.let { promptBudget(it,id,state) }.orEmpty()
        )
    }
    suspend fun localRuns(workspace: String): List<LocalRun> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val rows=JSONArray(localRunRequest(workspace,JSONObject().put("operation","list")))
            require(rows.length()<=10)
            val results=(0 until rows.length()).map { decodeLocalRun(rows.getJSONObject(it),workspace) }
            require(results.map { it.id }.toSet().size==results.size)
            results
        }
    }
    suspend fun submitLocalRun(workspace: String,id: String,prompt: String,mode: String,parent: String?, documents:Boolean=false, memories:Boolean=false,collection:String="",policy:LocalPolicy?=null,grant:LocalToolGrant?=null,explicitPlan:LocalMixedPlan?=null): LocalRun = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(mode in setOf("chat","team") && prompt.isNotBlank() &&
                prompt.encodeToByteArray().size<=(if (mode=="team") 2000 else 4000) && (mode=="chat" || parent==null))
            val body=JSONObject().put("operation","submit").put("id",UUID.fromString(id).toString())
                .put("mode",mode).put("prompt",prompt).put("max_output",256)
            body.put("use_documents",documents).put("use_memories",memories)
            if(documents && collection.isNotEmpty()){
                require(collection.length<=80)
                body.put("collection",collection)
            }
            if(policy!=null){
                require(mode=="team")
                body.put("policy",policy.encode())
            }
            if(grant!=null){
                require(policy!=null && (grant.agent=="answer" || grant.agent in policy.roles))
                body.put("grant",JSONObject().put("agent",grant.agent).put("tool",grant.tool))
            }
            if(explicitPlan!=null){
                require(mode=="team"&&grant==null&&parent==null&&explicitPlan.valid(policy))
                body.put("explicit_plan",explicitPlan.encode())
            }
            parent?.let { body.put("parent_id",UUID.fromString(it).toString()) }
            val row=JSONObject(localRunRequest(workspace,body))
            val value=decodeLocalRun(row,workspace)
            val actual=row.optJSONObject("policy")?.let {
                val roles=it.getJSONArray("roles")
                require(roles.length()<=4)
                LocalPolicy(List(roles.length()){ index -> roles.getString(index) },it.getInt("support_tokens"),it.getInt("parallelism"))
            }
            require(actual==policy && value.grant==grant && value.explicitPlan==explicitPlan && (documents||memories)==value.citations.isNotEmpty())
            require(value.id==id && value.mode==mode && value.prompt==prompt &&
                (if (row.isNull("parent_id")) null else row.getString("parent_id"))==parent)
            value
        }
    }
    suspend fun cancelLocalRun(workspace: String,id: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val data=JSONObject(localRunRequest(workspace,JSONObject().put("operation","cancel").put("id",UUID.fromString(id).toString())))
            require(data.getString("status") in setOf("CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"))
        }
    }
    suspend fun revokeLocalTool(workspace:String,run:LocalRun)=withContext(Dispatchers.IO){
        mutex.withLock {
            require(run.canRevokeTool)
            val bearer=access()
            val actor=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")
            require(actor==run.actor)
            val row=decodeLocalRun(JSONObject(localRunRequest(workspace,JSONObject().put("operation","revoke_tool").put("id",run.id).put("consent",true))),workspace)
            require(row.id==run.id && row.actor==actor && row.grant==run.grant && row.prompt==run.prompt && row.toolRevoked!=null)
        }
    }
    suspend fun revokeLocalNodeTool(workspace:String,run:LocalRun,task:String)=withContext(Dispatchers.IO){
        mutex.withLock {
            require(run.active && run.nodeTools.any{it.task==task && it.canRevoke})
            val bearer=access()
            val actor=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")
            require(actor==run.actor)
            val row=decodeLocalRun(JSONObject(localRunRequest(workspace,JSONObject().put("operation","revoke_node_tool")
                .put("id",run.id).put("task_id",task).put("consent",true))),workspace)
            require(row.id==run.id && row.actor==actor && row.prompt==run.prompt && row.explicitPlan==run.explicitPlan &&
                row.nodeTools.any{it.task==task && it.state=="revoked"})
        }
    }
    suspend fun forgetLocalRun(workspace: String,id: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val data=JSONObject(localRunRequest(workspace,JSONObject().put("operation","forget").put("id",UUID.fromString(id).toString())))
            require(data.getBoolean("removed"))
        }
    }
    private fun connectionRequest(workspace: String, method: String = "GET", body: JSONObject? = null, actor:String?=null): GeminiConnection {
        val path="/v1/workspaces/"+UUID.fromString(workspace).toString()+"/gemini-connection"
        val bearer=access()
        if(actor!=null)require(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")==actor)
        val row=JSONObject(request(endpoint(BuildConfig.API_ORIGIN,path),method,bearer,body=body))
        val state=row.getString("state")
        val revision=row.getInt("revision")
        val model=if(row.isNull("model_id")) null else row.getString("model_id")
        require(state in setOf("disconnected","pending_verification","credential_verified","verification_expired") && revision>=0 &&
            !row.getBoolean("inference_enabled") && (model==null || Regex("^models/[a-zA-Z0-9._-]{1,193}$").matches(model)))
        return GeminiConnection(state,revision,model)
    }
    suspend fun geminiConnection(workspace: String): GeminiConnection = withContext(Dispatchers.IO) {
        mutex.withLock { connectionRequest(workspace) }
    }
    suspend fun saveGeminiConnection(workspace: String,revision: Int,key: String,actor:String?=null): GeminiConnection = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(revision in 0 until Int.MAX_VALUE && key.length in 16..4096 && key.all { it.code in 33..126 })
            connectionRequest(workspace,"PUT",JSONObject().put("revision",revision).put("api_key",key),actor).also {
                require(it.revision==revision+1 && it.state=="pending_verification")
            }
        }
    }
    suspend fun disconnectGeminiConnection(workspace: String,revision: Int,actor:String?=null): GeminiConnection = withContext(Dispatchers.IO) {
        mutex.withLock { connectionRequest(workspace,"DELETE",JSONObject().put("revision",revision),actor).also { require(it.state=="disconnected") } }
    }
    suspend fun verifyGeminiConnection(workspace:String,revision:Int,actor:String?=null):GeminiConnection=withContext(Dispatchers.IO){
        mutex.withLock{
            require(revision>=0)
            connectionRequest(workspace,"POST",JSONObject().put("revision",revision),actor).also{require(it.revision==revision)}
        }
    }
    private suspend fun geminiRequest(workspace: String,body: JSONObject): String {
        body.put("workspace_id",UUID.fromString(workspace).toString())
        return contextPost("/v1/gemini/chats",access(),body)
    }
    private fun decodeGeminiRun(row: JSONObject,workspace: String): GeminiRun {
        val id=UUID.fromString(row.getString("id")).toString()
        val state=row.getString("state")
        val answerState=row.getString("answer_state")
        val prompt=row.getString("prompt")
        val model=row.getString("model_id")
        val maxOutput=row.get("max_output") as Int
        for (field in listOf("usage", "receipt", "timing"))
            require(row.isNull(field) || row.opt(field) is JSONObject)
        require(row.getString("workspace_id")==workspace && row.getString("kind")=="gemini_chat" &&
            state in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required") &&
            answerState in setOf("not_available","accounting_pending","available") &&
            prompt.encodeToByteArray().size in 1..4000 && maxOutput in 1..512 &&
            Regex("^models/[a-zA-Z0-9._-]{1,193}$").matches(model))
        val answer=if(row.isNull("answer")) null else row.get("answer") as String
        val usage=row.optJSONObject("usage")
        val tokens=if(answerState=="available") {
            require(state=="succeeded" && answer!=null && answer.isNotBlank() && answer.encodeToByteArray().size<=12000 && usage!=null)
            val i=usage.get("input_tokens") as Int
            val o=usage.get("output_tokens") as Int
            val t=usage.get("total_tokens") as Int
            require(usage.getString("cost_status")=="zero_verified" && i in 0..1000000 && o in 1..maxOutput && t in 1..1000000 && t>=i+o)
            o
        } else {
            require(answer==null && usage==null && ((state=="succeeded")== (answerState=="accounting_pending")))
            null
        }
        val receipt=row.optJSONObject("receipt")?.let{
            val delay=it.getLong("release_delay_ms")
            require(it.getString("request_id")==id && answerState=="available" && delay>=0)
            "Receipt "+UUID.fromString(it.getString("id"))+" · verified "+it.getString("verified_at")+
                " · recorded "+it.getString("recorded_at")+" · "+delay+" ms after answer"
        }
        val timing=row.optJSONObject("timing")?.let {
            val first=it.getLong("first_delta_ms")
            val duration=it.getLong("stream_ms")
            val reason=it.getString("finish_reason")
            require(answerState=="available" && duration in 0L..120000L && first in 0L..duration &&
                reason in setOf("stop","length"))
            first.toString()+" ms to first text · "+duration+" ms to completion · "+reason
        }
        return GeminiRun(id,state,prompt,model,maxOutput,answerState,answer,tokens,row.optString("error_code").takeUnless { it.isEmpty() || it=="null" },UUID.fromString(row.getString("actor_id")).toString(),
            usage?.getInt("total_tokens"), if(row.isNull("queue_to_answer_ms")) null else row.getLong("queue_to_answer_ms").also { require(it>=0) }, timing, receipt)
    }
    private fun parseIndex(row:JSONObject,workspace:String):IndexEntry {
        require(row.getString("workspace_id")==workspace)
        val stamp=row.getString("conversation_stamp")
        val count=row.getInt("turn_count")
        val revision=row.getInt("revision")
        require(Regex("[0-9a-f]{32}").matches(stamp) && count>0 && revision>=0)
        return IndexEntry(UUID.fromString(row.getString("id")).toString(),
            UUID.fromString(row.getString("actor_id")).toString(), stamp,count,revision,
            if(row.isNull("title")) "" else row.getString("title"),row.getString("preview"),
            row.getBoolean("pinned"),row.getBoolean("archived"),row.getBoolean("objective"))
    }

    suspend fun chatCopies(workspace:String,actor:String,action:String,id:String?=null,bytes:ByteArray?=null):CopyIndex =
        withContext(Dispatchers.IO) {
            mutex.withLock {
                require(action in setOf("list","read","save","delete") && (action=="list")== (id==null))
                require((action=="save")== (bytes!=null))
                val body=JSONObject().put("workspace_id",workspace).put("actor_id",actor)
                    .put("action",action).put("confirm",action=="save" || action=="delete")
                if(id!=null)body.put("id",id)
                if(bytes!=null){
                    require(bytes.size in 80..1048576)
                    body.put("ciphertext",android.util.Base64.encodeToString(bytes,android.util.Base64.NO_WRAP))
                }
                val receipt=JSONObject(contextPost("/v1/chat/copies",access(),body))
                require(receipt.getString("actor_id")==actor && receipt.getString("workspace_id")==workspace &&
                    receipt.getString("action")==action && (if(id==null)receipt.isNull("id") else receipt.getString("id")==id))
                val rows=receipt.getJSONArray("copies")
                require(rows.length()<=20)
                val entries=List(rows.length()){i->
                    val row=rows.getJSONObject(i)
                    CopyItem(UUID.fromString(row.getString("id")).toString(),row.getString("created_at"),
                        row.getInt("bytes").also{require(it in 80..1048576)})
                }
                require(entries.distinctBy{it.id}.size==entries.size)
                val item=entries.find{it.id==id}
                val encrypted=if(action=="read"){
                    android.util.Base64.decode(receipt.getString("ciphertext"),android.util.Base64.NO_WRAP)
                        .also{require(it.size==item?.size)}
                }else null
                if(action=="save")require(item!=null && item.size==bytes?.size)
                if(action=="delete")require(item==null)
                CopyIndex(actor,receipt.get("enabled") as Boolean,entries,encrypted)
            }
        }

    suspend fun searchIndex(workspace:String,query:String,archived:Boolean):List<IndexEntry> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val body=JSONObject().put("operation","browse").put("query",query).put("archived",archived)
            val rows=JSONArray(geminiRequest(workspace,body))
            require(rows.length()<=100)
            List(rows.length()){i->parseIndex(rows.getJSONObject(i),workspace)}.also { list ->
                require(list.all { it.archived==archived } && list.distinctBy { it.id }.size==list.size &&
                    list.map { it.actor }.distinct().size<=1)
            }
        }
    }

    suspend fun forgetConversation(workspace:String,row:IndexEntry) = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(!row.objective && row.count in 2..100)
            val body=JSONObject().put("operation","forget_thread").put("id",row.id)
                .put("turn_count",row.count).put("conversation_stamp",row.stamp).put("consent",true)
            require(JSONObject(geminiRequest(workspace,body)).getBoolean("removed"))
        }
    }

    suspend fun updateIndex(workspace:String,row:IndexEntry,title:String,pin:Boolean,archive:Boolean,group:Boolean)=withContext(Dispatchers.IO) {
        mutex.withLock {
            val body=JSONObject().put("operation","organize").put("id",row.id).put("revision",row.revision)
                .put("title",title).put("archived",archive).put("pinned",pin)
            if(group)body.put("conversation_stamp",row.stamp)
            val result=JSONArray(geminiRequest(workspace,body))
            require(result.length()==1)
            val next=parseIndex(result.getJSONObject(0),workspace)
            require(next.id==row.id && next.actor==row.actor && next.revision==row.revision+1 &&
                next.pinned==pin && next.archived==archive)
        }
    }

    suspend fun alternatives(workspace:String,source:GeminiRun,priority:String):List<GeminiAlternative> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val row=JSONObject(geminiRequest(workspace,JSONObject().put("operation","routes").put("priority",priority).put("source_id",source.id)))
            require(row.getString("priority")==priority)
            require(row.getString("workspace_id")==workspace && row.getString("actor_id")==source.actor &&
                row.getString("source_id")==source.id && row.getString("prompt")==source.prompt &&
                row.getInt("max_output")==source.maxOutput)
            val options=row.getJSONArray("options")
            require(options.length()<=16)
            List(options.length()) { index ->
                val item=options.getJSONObject(index)
                val model=item.getString("model_id")
                val bound=item.getInt("input_bound")
                val digest=item.getString("digest")
                require(model!=source.model && Regex("models/[a-zA-Z0-9._-]{1,193}").matches(model) &&
                    bound in 1..999999 && Regex("[0-9a-f]{64}").matches(digest))
                val timing=if(item.isNull("remaining_requests"))"" else buildString{
                    append(item.getLong("remaining_requests")).append(" requests left on the account")
                    if(item.getInt("samples")>0){
                        append(" · median settled tokens ").append(item.getLong("median_tokens"))
                        append(" · output limit stops ").append(item.getInt("length_stops"))
                        append(" · last day · ").append(item.getInt("samples")).append(" released samples")
                        append(" · median first text ").append(item.getInt("median_first_ms")).append(" ms")
                        append(" · median stream ").append(item.getInt("median_ms")).append(" ms")
                    }
                }
                GeminiAlternative(model,bound,digest,timing)
            }.also { require(it.distinctBy { item -> item.model }.size==it.size) }
        }
    }
    suspend fun authorizeAlternative(workspace:String,source:GeminiRun,option:GeminiAlternative,id:String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val command=JSONObject().put("operation","reroute").put("source_id",source.id).put("id",id)
                .put("model_id",option.model).put("digest",option.digest).put("consent",true)
            val row=decodeGeminiRun(JSONObject(geminiRequest(workspace,command)),workspace)
            require(row.id==id && row.actor==source.actor && row.prompt==source.prompt &&
                row.maxOutput==source.maxOutput && row.model==option.model)
        }
    }
    suspend fun compareGemini(workspace:String,ids:List<String>):List<GeminiRun> = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(ids.size in 2..4 && ids.distinct().size==ids.size)
            val command=JSONObject().put("operation","compare").put("ids",JSONArray(ids))
            val rows=JSONArray(geminiRequest(workspace,command))
            require(rows.length()==ids.size)
            List(ids.size){ index ->
                decodeGeminiRun(rows.getJSONObject(index),workspace).also {
                    require(it.id==ids[index] && it.answerState=="available")
                }
            }.also { require(it.map { row -> row.actor }.distinct().size==1) }
        }
    }
    suspend fun geminiRuns(workspace: String,thread:String?=null,offset:Int=0): List<GeminiRun> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val command=if(thread==null) JSONObject().put("operation","list") else
                JSONObject().put("operation","thread").put("source_id",thread).put("offset",offset)
            val rows=JSONArray(geminiRequest(workspace,command))
            require(rows.length()<=10)
            (0 until rows.length()).map { decodeGeminiRun(rows.getJSONObject(it),workspace) }.also { require(it.map { row->row.id }.toSet().size==it.size) }
        }
    }
    suspend fun readGeminiRun(workspace: String,id: String): GeminiRun = withContext(Dispatchers.IO) {
        mutex.withLock {
            decodeGeminiRun(JSONObject(geminiRequest(workspace,JSONObject().put("operation","read").put("id",UUID.fromString(id).toString()))),workspace)
                .also { require(it.id==id) }
        }
    }
    private fun decodeObjective(data: JSONObject, workspace: String, id: String): GeminiObjective {
        require(data.getString("workspace_id")==workspace && data.getString("root_id")==id)
        val rows=data.getJSONArray("steps")
        require(rows.length() in 1..4)
        val steps=List(rows.length()) { i ->
            val item=rows.getJSONObject(i)
            val run=decodeGeminiRun(item.getJSONObject("run"),workspace)
            require(run.actor==data.getString("actor_id"))
            item.getString("node") to run
        }
        val root=steps.first().second
        require(root.id==id && steps.all { it.second.model==root.model })
        val state=data.getString("status")
        val task=data.getString("task")
        require(state in setOf("waiting","ready","blocked","completed") && task.encodeToByteArray().size in 1..2400)
        fun pending(row:JSONObject):PendingRequest {
            val digest=row.getString("digest")
            val prompt=row.getString("prompt")
            val max=row.getInt("max_output")
            require(steps.all { it.second.answerState=="available" } && row.getString("model_id")==root.model)
            require(digest.matches(Regex("[a-f0-9]{64}")) && prompt.encodeToByteArray().size in 1..4000 && max in 1..512)
            val refs=row.getJSONArray("sources")
            require(refs.length()<=3)
            val sources=List(refs.length()){index->
                val source=refs.getString(index)
                steps.single{it.second.id==source}.first
            }
            require(sources.distinct().size==sources.size)
            return PendingRequest(sources,row.getString("role"),root.model,prompt,max,digest,
                if(row.isNull("id"))null else UUID.fromString(row.getString("id")).toString())
        }
        val next=data.optJSONObject("next")?.let(::pending)
        require((state=="ready")==(next!=null))
        val localJob=if(data.isNull("local_job")) null else UUID.fromString(data.getString("local_job")).toString()
        val outcome=if(data.isNull("local_outcome")) null else data.getString("local_outcome")
        val reason=if(data.isNull("reason")) null else data.getString("reason")
        require((localJob!=null)==(outcome=="queued"))
        require(outcome==null || outcome in setOf("queued","pending","expired","unavailable"))
        require(reason==null || (reason in setOf("stopped","missing_request","budget_unavailable") && state=="blocked"))
        val budget=data.optJSONObject("budget")?.let{b->
            ObjectiveBudget(b.getInt("limit"),b.getInt("reserved"),b.getInt("released"),b.getInt("support_limit"),b.getInt("support_reserved")).also {
                require(it.limit in 1..1280 && it.supportLimit in 0..768 && it.limit-it.supportLimit in 1..512 &&
                    it.reserved in 0..it.limit && it.released in 0..it.reserved && it.supportReserved in 0..it.supportLimit &&
                    it.reserved==steps.sumOf{step->step.second.maxOutput} &&
                    it.released==steps.sumOf{step->step.second.outputTokens?:0} &&
                    it.supportReserved==steps.filter{step->step.first!="answer"}.sumOf{step->step.second.maxOutput} &&
                    (next==null||it.reserved+next.maximum<=it.limit))
            }
        }
        val siblings=data.optJSONObject("siblings")?.let { pair ->
            val revision=pair.getInt("revision")
            val members=pair.getJSONArray("children")
            require(state=="ready" && budget!=null && next!=null && revision in 1..2147483646 && members.length()==2)
            val children=List(2){pending(members.getJSONObject(it))}
            require(children.first()==next && children.map{it.id}.toSet().size==2 && children.map{it.digest}.toSet().size==2 &&
                children.all{child->child.id!=null && steps.none{it.second.id==child.id} &&
                    child.role in setOf("analyze","outline","critique","compose","chat") && child.maximum<=256} &&
                budget.reserved+children.sumOf{it.maximum}<=budget.limit &&
                budget.supportReserved+children.sumOf{it.maximum}<=budget.supportLimit)
            SiblingBatch(revision,children)
        }
        val tokenBudget=data.optJSONObject("token_budget")?.let{b->
            require(b.getString("workspace_id")==workspace && b.getString("actor_id")==root.actor && b.getString("root_id")==id)
            ObjectiveTokenBudget(b.getInt("input_limit"),b.getInt("total_limit"),b.getInt("input_reserved"),b.getInt("total_reserved"),
                b.getInt("input_charged"),b.getInt("total_charged"),b.getInt("verified_input"),b.getInt("verified_total"),
                b.getInt("reservations"),b.getInt("unsettled"),b.getBoolean("within_limit")).also{require(it.withinLimit||state!="ready")}
        }
        return GeminiObjective(id,task,state,steps,next,localJob,outcome,reason,budget,siblings,tokenBudget)
    }
    suspend fun objective(workspace:String,root:String,approvedDigest:String?=null,stop:Boolean=false):GeminiObjective = withContext(Dispatchers.IO) {
        mutex.withLock {
            val body=JSONObject().put("operation",if(stop)"objective_stop" else "objective_read").put("root_id",root)
            if(approvedDigest!=null) body.put("operation","objective_advance").put("digest",approvedDigest).put("consent",true)
            decodeObjective(JSONObject(geminiRequest(workspace,body)),workspace,root)
        }
    }
    suspend fun approveSiblings(workspace:String,root:String,pair:SiblingBatch):GeminiObjective = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(pair.children.size==2)
            val children=JSONArray()
            pair.children.forEach{child->
                children.put(JSONObject().put("id",requireNotNull(child.id)).put("digest",child.digest).put("consent",true))
            }
            val body=JSONObject().put("operation","objective_siblings").put("root_id",root)
                .put("revision",pair.revision).put("children",children)
            decodeObjective(JSONObject(geminiRequest(workspace,body)),workspace,root)
        }
    }
    suspend fun hostedEffectCapacity(workspace:String):HostedEffectCapacity {
        val actor=approvalIdentity()
        return withContext(Dispatchers.IO) {
            mutex.withLock {
                val row=JSONObject(geminiRequest(workspace,JSONObject().put("operation","hosted_capacity")))
                val enforced=row.getBoolean("enforced")
                val status=row.getString("scope_status")
                val validUntil=if(row.isNull("policy_valid_until"))null else row.getString("policy_valid_until")
                val revision=row.getInt("revision")
                val claimed=row.getLong("own_claimed")
                val uncertain=row.getLong("own_uncertain")
                require(row.getString("workspace_id")==workspace && row.getString("actor_id")==actor &&
                    row.getBoolean("one_in_flight") && revision>=0 && claimed>=0 && uncertain>=0 &&
                    status in setOf("inactive","expired","missing","blocked","configured") &&
                    enforced==(validUntil!=null) && enforced==(status!="inactive"))
                HostedEffectCapacity(revision,enforced,status,validUntil,claimed,uncertain)
            }
        }
    }
    suspend fun retainedObjective(workspace:String,root:String):RetainedObjective {
        val actor=approvalIdentity()
        val canonical=UUID.fromString(root).toString()
        return withContext(Dispatchers.IO){
            mutex.withLock {
                val row=JSONObject(geminiRequest(workspace,JSONObject().put("operation","objective_recovery").put("root_id",canonical)))
                require(row.getString("root_id")==canonical && row.getString("workspace_id")==workspace && row.getString("actor_id")==actor)
                val status=row.getString("root_status")
                val raw=row.getJSONArray("entries")
                require(status in setOf("retained","unavailable") && raw.length() in 1..4)
                val entries=List(raw.length()){i->
                    val entry=raw.getJSONObject(i)
                    val node=entry.getString("node")
                    val state=entry.getString("state")
                    val answer=entry.getString("answer_state")
                    val receipt=if(entry.isNull("receipt_id"))null else UUID.fromString(entry.getString("receipt_id")).toString()
                    val output=if(entry.isNull("released_output_tokens"))null else entry.getInt("released_output_tokens")
                    require(node.matches(Regex("[a-z][a-z0-9_-]{0,23}")) &&
                        state in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required") &&
                        answer in setOf("not_available","accounting_pending","available") &&
                        ((answer=="available")== (output!=null)) &&
                        (output==null||output in 1..512&&state=="succeeded") && (answer=="available"||receipt==null))
                    RetainedObjectiveEntry(UUID.fromString(entry.getString("id")).toString(),node,state,answer,entry.getString("expires_at"),receipt,output)
                }
                require(entries.map{it.id}.distinct().size==entries.size && entries.map{it.node}.distinct().size==entries.size &&
                    entries.any{it.id==canonical}==(status=="retained"))
                RetainedObjective(canonical,workspace,actor,status,entries)
            }
        }
    }
    suspend fun forgetRetainedObjective(workspace:String,view:RetainedObjective) {
        val actor=approvalIdentity()
        require(view.workspace==workspace&&view.actor==actor&&view.deletable&&view.entries.size in 1..4)
        withContext(Dispatchers.IO){
            mutex.withLock {
                val raw=geminiRequest(workspace,JSONObject().put("operation","objective_forget").put("root_id",view.root)
                    .put("ids",JSONArray(view.entries.map{it.id})).put("consent",true))
                require(JSONObject(raw).getBoolean("removed"))
            }
        }
    }
    suspend fun recoveryRun(workspace:String,objective:GeminiObjective):LocalRun = withContext(Dispatchers.IO) {
        mutex.withLock {
            val job=requireNotNull(objective.localJob)
            val raw=JSONObject(localRunRequest(workspace,JSONObject().put("operation","read").put("id",job)))
            val run=decodeLocalRun(raw,workspace)
            require(run.id==job && run.actor==objective.steps.first().second.actor && run.prompt==objective.task &&
                run.mode=="chat" && raw.isNull("parent_id"))
            run
        }
    }
    suspend fun privateContext(workspace:String,body:JSONObject,reviewed:JSONObject?):JSONObject=withContext(Dispatchers.IO){
        mutex.withLock{
            val actor=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
                bearer=access(),key=publicKey())).getString("id")
            if(reviewed!=null)require(reviewed.getString("actor_id")==actor && reviewed.getString("workspace_id")==workspace &&
                reviewed.getString("id")==body.getString("id"))
            val row=JSONObject(geminiRequest(workspace,body))
            require(row.getString("actor_id")==actor && row.getString("workspace_id")==workspace &&
                row.getString("id")==body.getString("id"))
            if(reviewed==null){
                val docs=row.getJSONArray("documents").length()
                val memories=row.getJSONArray("memory_ids").length()
                require(row.getString("mode")==body.getString("mode") && docs<=4 && memories<=2 && docs+memories>0 &&
                    row.getString("prompt").toByteArray().size in 1..4000 && row.getInt("max_output") in 1..512 &&
                    Regex("^models/[a-zA-Z0-9._-]{1,193}$").matches(row.getString("model_id")) &&
                    Regex("^[0-9a-f]{64}$").matches(row.getString("digest")))
            }else{
                val run=decodeGeminiRun(row,workspace)
                require(run.prompt==reviewed.getString("prompt") && run.maxOutput==reviewed.getInt("max_output") &&
                    run.model==reviewed.getString("model_id"))
            }
            row
        }
    }

    suspend fun previewChatTurn(workspace:String,source:String,action:String,prompt:String):JSONObject=withContext(Dispatchers.IO){
        mutex.withLock {
            val actor=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
                bearer=access(),key=publicKey())).getString("id")
            val id=UUID.randomUUID().toString()
            val query=JSONObject().put("operation","turn_preview").put("source_id",source).put("id",id).put("action",action)
            if(action!="regenerate")query.put("prompt",prompt).put("max_output",256)
            val view=JSONObject(geminiRequest(workspace,query))
            require(view.getString("actor_id")==actor && view.getString("workspace_id")==workspace &&
                view.getString("id")==id && view.getString("source_id")==source && view.getString("action")==action &&
                (action=="continue" || view.getString("prompt")==prompt) &&
                view.getString("destination")=="https://generativelanguage.googleapis.com/v1beta/"+view.getString("model_id")+":streamGenerateContent?alt=sse" &&
                view.getInt("max_output") in 1..512 && Regex("^[a-f0-9]{64}$").matches(view.getString("decision")))
            view
        }
    }

    suspend fun submitGeminiRun(workspace: String,id: String,prompt: String,consent: Boolean,source:String?=null,action:String="continue",recovery:Boolean=false,aggregateInput:Int?=null,aggregateTotal:Int?=null,review:JSONObject?=null): GeminiRun = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(!recovery || (source==null && prompt.encodeToByteArray().size<=1200))
            require((aggregateInput==null&&aggregateTotal==null)||(source==null&&prompt.encodeToByteArray().size<=2400&&
                (aggregateInput==null||aggregateInput in 1..3999996)&&(aggregateTotal==null||aggregateTotal in 2..4001280)))
            require(consent && prompt.isNotBlank() && prompt.encodeToByteArray().size in 1..4000)
            if(source!=null) {
                require(action in setOf("continue","edit","regenerate") && (action!="continue" || prompt.encodeToByteArray().size<=2000))
                require(review!=null && review.getString("id")==id && review.getString("source_id")==source &&
                    review.getString("workspace_id")==workspace && review.getString("action")==action)
                val turn=JSONObject().put("operation","turn_submit").put("action",action).put("decision",review.getString("decision"))
                    .put("source_id",source).put("id",id).put("consent",true)
                if(action!="regenerate") turn.put("prompt",prompt).put("max_output",256)
                val reply=JSONObject(geminiRequest(workspace,turn))
                require(reply.getString("actor_id")==review.getString("actor_id"))
                return@withLock decodeGeminiRun(reply,workspace).also {
                    require(it.id==id && it.prompt==review.getString("prompt") && it.model==review.getString("model_id") &&
                        it.maxOutput==review.getInt("max_output"))
                }
            }
            if(prompt.encodeToByteArray().size<=2400){
                val start=JSONObject().put("operation","objective_start").put("id",id).put("allow_local_recovery",recovery)
                    .put("task",prompt).put("max_output",256).put("consent",true)
                aggregateInput?.let{start.put("aggregate_input_limit",it)}
                aggregateTotal?.let{start.put("aggregate_total_limit",it)}
                val view=decodeObjective(JSONObject(geminiRequest(workspace,start)),workspace,id)
                val manifest=JSONObject(view.steps.first().second.prompt)
                require(view.task==prompt && (if(manifest.isNull("aggregate_input_limit"))null else manifest.getInt("aggregate_input_limit"))==aggregateInput &&
                    (if(manifest.isNull("aggregate_total_limit"))null else manifest.getInt("aggregate_total_limit"))==aggregateTotal)
                return@withLock view.steps.first().second
            }
            val body=JSONObject().put("operation","submit").put("id",UUID.fromString(id).toString())
                .put("prompt",prompt).put("max_output",256).put("consent",true)
            decodeGeminiRun(JSONObject(geminiRequest(workspace,body)),workspace)
                .also { require(it.id==id && it.prompt==prompt && it.maxOutput==256) }
        }
    }
    suspend fun cancelGeminiRun(workspace: String,id: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val row=JSONObject(geminiRequest(workspace,JSONObject().put("operation","cancel").put("id",UUID.fromString(id).toString())))
            require(row.getString("status") in setOf("CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"))
        }
    }
    suspend fun forgetGeminiRun(workspace: String,id: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val row=JSONObject(geminiRequest(workspace,JSONObject().put("operation","forget").put("id",UUID.fromString(id).toString())))
            require(row.getBoolean("removed"))
        }
    }
    // Read-only snapshots over the existing private HTTPS ingress. The
    // session lock protects token refresh, not the long-lived connection.
    private suspend fun runEvents(path:String,workspace:String,snapshot:suspend(JSONObject)->Boolean) {
        val canonical=UUID.fromString(workspace).toString()
        val bearer=mutex.withLock{access()}
        val connection=endpoint(BuildConfig.API_ORIGIN,path,"workspace_id=$canonical").openConnection() as HttpsURLConnection
        try {
            connection.requestMethod="GET"
            connection.instanceFollowRedirects=false
            connection.connectTimeout=5000
            connection.readTimeout=12000
            connection.useCaches=false
            connection.setRequestProperty("Accept","text/event-stream")
            connection.setRequestProperty("Accept-Encoding","identity")
            connection.setRequestProperty("Authorization","Bearer $bearer")
            val status=connection.responseCode
            if(status==401||status==403)throw SecurityException("Run access denied")
            require(status==200 && connection.contentType?.substringBefore(';')?.trim()?.lowercase()=="text/event-stream" &&
                (connection.contentEncoding?:"identity").lowercase()=="identity")
            var total=0
            var count=0
            var seen=false
            var data:String?=null
            var event:String?=null
            val line=ByteArrayOutputStream()
            val deadline=System.nanoTime()+35_000_000_000L
            BufferedInputStream(connection.inputStream).use{ input->
                while(true){
                    currentCoroutineContext().ensureActive()
                    val byte=input.read()
                    if(byte<0)break
                    total++
                    require(total<=4*1024*1024 && System.nanoTime()<deadline)
                    if(byte!=10){
                        require(line.size()<256*1024)
                        line.write(byte)
                        continue
                    }
                    val value=line.toByteArray().decodeToString(throwOnInvalidSequence=true).removeSuffix("\r")
                    line.reset()
                    when {
                        value.isEmpty()->{
                            val payload=data
                            if(payload!=null){
                                require(++count<=64)
                                when(event){
                                    null->{seen=true;if(snapshot(JSONObject(checkedJson(payload))))return}
                                    "reconnect"->{require(seen&&payload=="{}");return}
                                    "unavailable"->throw SecurityException("Run access unavailable")
                                    else->error("Invalid run event")
                                }
                            }else require(event==null)
                            data=null;event=null
                        }
                        value.startsWith("data: ")->{require(data==null);data=value.substring(6)}
                        value.startsWith("event: ")->{
                            require(event==null)
                            event=value.substring(7)
                            require(event=="reconnect"||event=="unavailable")
                        }
                        value==": heartbeat"->Unit
                        else->error("Invalid run event")
                    }
                }
            }
            require(seen && line.size()==0 && data==null && event==null)
        }finally{connection.disconnect()}
    }
    suspend fun watchLocalRun(workspace:String,run:LocalRun,onSnapshot:(LocalRun)->Unit)=withContext(Dispatchers.IO){
        runEvents("/v1/local/runs/"+UUID.fromString(run.id).toString()+"/events",workspace){raw->
            val row=decodeLocalRun(raw,workspace)
            require(row.id==run.id&&row.actor==run.actor&&row.prompt==run.prompt&&row.mode==run.mode)
            withContext(Dispatchers.Main.immediate){onSnapshot(row)}
            !row.active
        }
    }
    suspend fun watchGeminiRun(workspace:String,run:GeminiRun,onSnapshot:(GeminiRun)->Unit)=withContext(Dispatchers.IO){
        runEvents("/v1/gemini/chats/"+UUID.fromString(run.id).toString()+"/events",workspace){raw->
            val row=decodeGeminiRun(raw,workspace)
            require(row.id==run.id&&row.actor==run.actor&&row.prompt==run.prompt&&row.model==run.model&&row.maxOutput==run.maxOutput)
            withContext(Dispatchers.Main.immediate){onSnapshot(row)}
            !row.active&&row.answerState!="accounting_pending"
        }
    }
    suspend fun streamLocalChat(workspace:String,requestId:String,prompt:String,onText:(String)->Unit):LocalCompletion=coroutineScope {
        val canonical=UUID.fromString(workspace).toString()
        val id=UUID.fromString(requestId).toString()
        require(prompt.isNotBlank()&&prompt.encodeToByteArray().size<=4096)
        val bearer=withContext(Dispatchers.IO){mutex.withLock{access()}}
        val url=endpoint(BuildConfig.API_ORIGIN,"/v1/local/chat-stream")
        val connection=url.openConnection() as HttpsURLConnection
        val requestBody=JSONObject().put("workspace_id",canonical).put("request_id",id)
            .put("messages",JSONArray().put(JSONObject().put("role","user").put("content",prompt)))
            .put("max_output_tokens",256).toString().encodeToByteArray()
        suspendCancellableCoroutine<LocalCompletion>{ continuation->
            val job=launch(Dispatchers.IO){
                try {
                    connection.requestMethod="POST"
                    connection.instanceFollowRedirects=false
                    connection.connectTimeout=5000
                    connection.readTimeout=75000
                    connection.useCaches=false
                    connection.setRequestProperty("Authorization","Bearer $bearer")
                    connection.setRequestProperty("Content-Type","application/json")
                    connection.setRequestProperty("Accept","text/event-stream")
                    connection.setRequestProperty("Accept-Encoding","identity")
                    connection.doOutput=true
                    connection.setFixedLengthStreamingMode(requestBody.size)
                    connection.outputStream.use{it.write(requestBody)}
                    require(connection.responseCode==200&&
                        connection.contentType?.substringBefore(';')?.trim()?.lowercase()=="text/event-stream"&&
                        (connection.contentEncoding?:"identity").lowercase()=="identity")
                    var total=0;var sequence=0;var size=0
                    var event:String?=null;var data:String?=null
                    val line=ByteArrayOutputStream()
                    val text=StringBuilder()
                    val deadline=System.nanoTime()+78_000_000_000L
                    val result=BufferedInputStream(connection.inputStream).use{input->
                        var finished:LocalCompletion?=null
                        while(finished==null){
                            currentCoroutineContext().ensureActive()
                            val byte=input.read()
                            require(byte>=0&&++total<=1024*1024&&System.nanoTime()<deadline)
                            if(byte!=10){require(line.size()<256*1024);line.write(byte);continue}
                            val value=line.toByteArray().decodeToString(throwOnInvalidSequence=true).removeSuffix("\r")
                            line.reset()
                            when{
                                value.isEmpty()->{
                                    val row=JSONObject(checkedJson(checkNotNull(data)))
                                    require(row.getString("workspace_id")==canonical&&row.getString("request_id")==id&&
                                        row.getInt("sequence")==++sequence&&sequence<=2049)
                                    when(event){
                                        "delta"->{
                                            val delta=row.getString("text")
                                            require(delta.isNotEmpty())
                                            size+=delta.encodeToByteArray().size;require(size<=32768)
                                            text.append(delta)
                                            withContext(Dispatchers.Main.immediate){onText(text.toString())}
                                        }
                                        "complete"->{
                                            val result=row.getJSONObject("result")
                                            val output=result.getInt("completion_tokens")
                                            val tokens=result.getInt("prompt_tokens")
                                            require(result.getString("model")=="thinkframe-local"&&
                                                result.getString("cost_status")=="local_no_provider_charge"&&
                                                result.getString("finish_reason") in setOf("stop","length")&&
                                                result.getString("text")==text.toString()&&text.isNotBlank()&&
                                                output in 1..256&&tokens in 1..4096&&tokens+output<=4096)
                                            finished=LocalCompletion(text.toString(),output)
                                        }
                                        else->error("Local stream interrupted")
                                    }
                                    event=null;data=null
                                }
                                value.startsWith("event: ")->{
                                    require(event==null);event=value.substring(7)
                                    require(event in setOf("delta","complete","unavailable"))
                                }
                                value.startsWith("data: ")->{require(data==null);data=value.substring(6)}
                                else->error("Invalid local stream")
                            }
                        }
                        checkNotNull(finished)
                    }
                    continuation.resumeWith(Result.success(result))
                }catch(e:CancellationException){continuation.cancel(e)}
                catch(_:Exception){continuation.resumeWith(Result.failure(IllegalStateException("Local stream unavailable")))}
                finally{connection.disconnect()}
            }
            continuation.invokeOnCancellation { job.cancel();connection.disconnect() }
        }
    }
    private fun approvalRequest(workspace: String,body: JSONObject): String {
        body.put("workspace_id",UUID.fromString(workspace).toString())
        return request(endpoint(BuildConfig.API_ORIGIN,"/v1/approvals"),"POST",access(),body=body)
    }
    private fun decodeApproval(row: JSONObject,workspace: String): ShareApproval {
        require(row.getString("workspace_id")==workspace && row.getString("action")=="share_document")
        val revision=row.getString("revision")
        val digest=row.getString("content_digest")
        val state=row.getString("state")
        val title=row.getString("title")
        require(Regex("^[0-9a-f]{64}$").matches(revision) && Regex("^[0-9a-f]{64}$").matches(digest) &&
            state in setOf("pending","approved","rejected","revoked","executed","expired") && title.length<=160)
        return ShareApproval(UUID.fromString(row.getString("id")).toString(),
            UUID.fromString(row.getString("requester_id")).toString(),UUID.fromString(row.getString("document_id")).toString(),
            title,revision,digest,state,if(row.isNull("reviewer_id")) null else UUID.fromString(row.getString("reviewer_id")).toString(),
            row.getString("expires_at"))
    }
    suspend fun approvalIdentity(): String = withContext(Dispatchers.IO) {
        mutex.withLock {
            UUID.fromString(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
                bearer=access(),key=publicKey())).getString("id")).toString()
        }
    }
    suspend fun knowledge(workspace:String,operation:String,fields:JSONObject):Any = withContext(Dispatchers.IO){
        mutex.withLock{
            val body=fields.put("workspace_id",workspace).put("operation",operation)
            val response=JSONObject(contextPost("/v1/knowledge",access(),body))
            require(response.getString("operation")==operation)
            response.get("data")
        }
    }

    private fun documentBytes(resolver:android.content.ContentResolver,uri:android.net.Uri):ByteArray {
        require(uri.scheme=="content")
        val data=ByteArray(32769)
        var count=0
        checkNotNull(resolver.openInputStream(uri)).use { input ->
            while(count<data.size){
                val chunk=input.read(data,count,data.size-count)
                if(chunk<0)break
                require(chunk>0)
                count+=chunk
            }
        }
        require(count in 1..32768)
        return data.copyOf(count)
    }

    suspend fun knowledgeDraft(workspace:String,resolver:android.content.ContentResolver,uri:android.net.Uri,
                               includeImages:Boolean):Pair<String,String> = withContext(Dispatchers.IO) {
        require(uri.scheme=="content")
        val type=checkNotNull(resolver.getType(uri))
        if(type in knowledgeTextTypes) {
            val bytes=documentBytes(resolver,uri)
            val text=bytes.decodeToString(throwOnInvalidSequence=true).removePrefix("\uFEFF")
            require(text.isNotBlank() && '\u0000' !in text)
            text to type
        } else {
            val kind=previewFormats.getValue(type)
            documentPreview(workspace,kind,documentBytes(resolver,uri),
                includeImages && kind in setOf("docx","odt","pptx")) to "text/plain"
        }
    }

    suspend fun tableDraft(workspace:String,resolver:android.content.ContentResolver,
                           uri:android.net.Uri,workbook:Boolean):String = withContext(Dispatchers.IO) {
        require(uri.scheme=="content")
        val mime=resolver.getType(uri)
        require(if(workbook) previewFormats[mime]=="xlsx" else mime=="text/csv")
        val bytes=documentBytes(resolver,uri)
        val text=if(workbook) documentPreview(workspace,"xlsx_csv",bytes) else {
            require(bytes.size<=16384)
            bytes.decodeToString(throwOnInvalidSequence=true).removePrefix("\uFEFF")
        }
        require(text.isNotBlank() && text.toByteArray().size<=16384 && '\u0000' !in text)
        text
    }

    suspend fun documentPreview(workspace:String,resolver:android.content.ContentResolver,uri:android.net.Uri,includeImages:Boolean=false):String =
        withContext(Dispatchers.IO){
            require(uri.scheme=="content")
            val kind=previewFormats.getValue(checkNotNull(resolver.getType(uri)))
            documentPreview(workspace,kind,documentBytes(resolver,uri),includeImages)
        }

    suspend fun documentPreview(workspace:String,kind:String,bytes:ByteArray,includeImages:Boolean=false):String = withContext(Dispatchers.IO) {
        mutex.withLock {
            require((kind in previewFormats.values || kind=="xlsx_csv" && !includeImages) && bytes.size in 1..32768)
            val body=JSONObject().put("workspace_id",workspace).put("operation","office_preview").put("include_images",includeImages)
                .put("kind",kind).put("content",android.util.Base64.encodeToString(bytes,android.util.Base64.NO_WRAP))
            val result=JSONObject(request(endpoint(BuildConfig.API_ORIGIN,"/v1/knowledge"),"POST",access(),body=body))
            require(result.get("operation")=="office_preview" && result.get("data") is String)
            result.getString("data").also { require(it.toByteArray().size in 1..32768 && '\u0000' !in it) }
        }
    }

    suspend fun groupCsv(workspace:String,csv:String,by:String,measure:String,rows:Int) = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(csv.toByteArray().size in 1..16384 && rows in 1..250)
            require(listOf(by,measure).all { it.toByteArray().size in 1..40 })
            val body=JSONObject().put("workspace_id",workspace).put("operation","group_csv")
                .put("csv",csv).put("group_by",by).put("measure",measure)
            val result=JSONObject(request(endpoint(BuildConfig.API_ORIGIN,"/v1/library"),"POST",access(),body=body))
            require(result.length()==4 && result.get("rows")==rows && result.get("group_by")==by && result.get("measure")==measure)
            val groups=result.getJSONArray("groups")
            require(groups.length() in 1..rows)
            val labels=mutableSetOf<String>()
            val decimal=Regex("-?[0-9]{1,15}(?:[.][0-9]{1,9})?")
            var total=0
            val values=List(groups.length()){ index ->
                val group=groups.getJSONObject(index)
                val name=group.get("label") as String
                require(name.toByteArray().size<=256 && labels.add(name))
                val counts=listOf("numeric","missing","other").map { group.get(it) as Int }
                require(counts.all { it in 0..rows } && counts.sum()>0)
                total+=counts.sum()
                require(group.length()==(if(counts.first()==0) 4 else 9))
                if(counts.first()>0) for(key in listOf("minimum","maximum","total","mean","median")){
                    require(decimal.matches(group.get(key) as String))
                }
                group
            }
            require(total==rows)
            values
        }
    }

    suspend fun profileCsv(workspace:String,csv:String):JSONObject = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(csv.toByteArray().size in 1..16384 && '\u0000' !in csv)
            val body=JSONObject().put("workspace_id",workspace).put("operation","profile_csv").put("csv",csv)
            JSONObject(request(endpoint(BuildConfig.API_ORIGIN,"/v1/library"),"POST",access(),body=body))
                .also { validateTableProfile(it) }
        }
    }

    suspend fun studio(workspace:String,task:String,prompt:String,docs:Boolean,csv:String,doi:String="",useDataCite:Boolean=false)=withContext(Dispatchers.IO){
        val tool=if(useDataCite)"datacite_record" else "crossref_work"
        mutex.withLock{
            val body=JSONObject().put("workspace_id",workspace).put("mode","chat").put("task",task)
                .put("max_output_tokens",512).put("use_documents",docs)
                .put("messages",JSONArray().put(JSONObject().put("role","user").put("content",prompt)))
            if(task=="data"){
                require(!docs && csv.isNotBlank() && csv.toByteArray().size<=16384)
                body.put("data_csv",csv)
            }
            if(doi.isNotEmpty()){
                require(task=="research"&&!docs)
                body.put("grant",JSONObject().put("agent","answer").put("tool",tool).put("doi",doi).put("consent",true))
            }
            val row=JSONObject(request(endpoint(BuildConfig.API_ORIGIN,"/v1/local/context-chat"),"POST",access(),body=body))
            if(doi.isNotEmpty()){
                val receipt=row.getJSONObject("tool_activity")
                require(receipt.getString("agent")=="answer"&&receipt.getString("tool")==tool&&
                    receipt.getJSONObject("data").getString("doi")==doi)
            }else require(row.isNull("tool_activity"))
            val result=row.getJSONObject("result")
            require(result.getString("cost_status")=="local_no_provider_charge" &&
                result.getString("text").toByteArray().size<=12000 && row.getJSONArray("memory_ids").length()==0 &&
                row.getJSONArray("documents").length()<=(if(docs)4 else 0) && (task=="data")==!row.isNull("data_profile"))
            if(task=="data")validateTableProfile(row.getJSONObject("data_profile"))
            row
        }
    }

    suspend fun studioAssets(workspace:String,fields:JSONObject)=withContext(Dispatchers.IO){
        mutex.withLock{
            val bearer=access()
            val actor=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
                bearer=bearer,key=publicKey())).getString("id")
            val body=fields.put("workspace_id",workspace).put("kind","artifact")
            val rows=JSONArray(request(endpoint(BuildConfig.API_ORIGIN,"/v1/library"),"POST",bearer,body=body))
            require(rows.length()<=30)
            List(rows.length()){index->
                val row=rows.getJSONObject(index)
                require(row.getString("workspace_id")==workspace && row.getString("actor_id")==actor &&
                    row.getString("kind")=="artifact" && (!fields.has("id")||fields.getString("id")==row.getString("id")))
                row
            }
        }
    }

    suspend fun mediaObject(workspace:String,actor:String,path:String,action:String,upload:ByteArray?=null):ByteArray=withContext(Dispatchers.IO){
        mutex.withLock{
            val bearer=access()
            require(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")==actor)
            val mime=mediaType(workspace,actor,path)
            val base="/storage/v1/object/"
            if(action=="delete"){
                val reply=request(endpoint(BuildConfig.SUPABASE_ORIGIN,base+"thinkframe-media"),"DELETE",bearer,publicKey(),
                    JSONObject().put("prefixes",JSONArray().put(path)))
                val removed=JSONArray(reply)
                require(removed.length()==1 && removed.getJSONObject(0).opt("name")==path)
                return@withLock ByteArray(0)
            }
            val reading=action=="download"
            val url=endpoint(BuildConfig.SUPABASE_ORIGIN,base+(if(reading)"authenticated/" else "")+"thinkframe-media/"+path)
            val conn=url.openConnection() as HttpsURLConnection
            try{
                conn.instanceFollowRedirects=false;conn.connectTimeout=5000;conn.readTimeout=75000;conn.useCaches=false
                conn.setRequestProperty("Authorization","Bearer "+bearer)
                conn.setRequestProperty("apikey",publicKey())
                conn.setRequestProperty("Accept-Encoding","identity")
                if(!reading){
                    require(action=="upload"&&upload!=null&&upload.size in 1..33554432)
                    conn.requestMethod="POST";conn.doOutput=true
                    conn.setRequestProperty("Content-Type",mime)
                    conn.setRequestProperty("Cache-Control","max-age=0")
                    conn.setRequestProperty("x-upsert","false")
                    conn.setFixedLengthStreamingMode(upload.size)
                    conn.outputStream.use{it.write(upload)}
                }
                require(conn.responseCode in 200..299 && (!reading || conn.responseCode==200))
                require(conn.contentType?.substringBefore(';')==(if(reading)mime else "application/json"))
                require(conn.contentEncoding==null || conn.contentEncoding.equals("identity",ignoreCase=true))
                require(conn.getHeaderField("Content-Range")==null)
                val bytes=conn.inputStream.use{readMedia(it,if(reading)33554432 else 8192)}
                require(conn.contentLengthLong<0 || conn.contentLengthLong==bytes.size.toLong())
                if(!reading){
                    val receipt=JSONObject(checkedJson(bytes.decodeToString(throwOnInvalidSequence=true)))
                    require(receipt.opt("Key")=="thinkframe-media/"+path)
                }
                bytes
            }finally{conn.disconnect()}
        }
    }

    suspend fun team(workspace:String,actor:String,target:String?=null,role:String?=null):List<TeamMember> =
        withContext(Dispatchers.IO){
            mutex.withLock{
                require(UUID.fromString(workspace).toString()==workspace)
                val bearer=access()
                require(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")==actor)
                val url=endpoint(BuildConfig.API_ORIGIN,"/v1/workspaces/"+workspace+"/members")
                if(target!=null){
                    require(target!=actor && UUID.fromString(target).toString()==target)
                    val body=JSONObject().put("userId",target)
                    if(role!=null)body.put("role",role)
                    val reply=JSONObject(request(url,if(role==null)"DELETE" else "PATCH",bearer=bearer,body=body))
                    if(role==null)require(reply.getBoolean("ok"))
                    else {
                        val item=reply.getJSONObject("member")
                        require(item.getString("workspace_id")==workspace && item.getString("user_id")==target && item.getString("role")==role)
                    }
                }
                val rows=JSONObject(request(url,bearer=bearer)).getJSONArray("members")
                require(rows.length() in 1..1000)
                List(rows.length()){i->
                    val item=rows.getJSONObject(i)
                    val id=item.getString("user_id")
                    require(UUID.fromString(id).toString()==id)
                    TeamMember(id,item.getString("role"),item.getString("status"))
                }.also{items->
                    require(items.distinctBy{it.id}.size==items.size && items.any{it.id==actor && it.status=="active"})
                }
            }
        }

    suspend fun templateCommand(workspace:String,actor:String,kind:String,body:JSONObject):String=withContext(Dispatchers.IO){
        mutex.withLock{
            val bearer=access()
            require(JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),bearer=bearer,key=publicKey())).getString("id")==actor)
            val path=when(kind){
                "routes"->"/v1/intelligence/routes"
                "objectives"->"/v1/intelligence/objectives"
                "modelRoute"->"/v1/autonomous/model-route"
                "modelTransition"->"/v1/autonomous/model-transition"
                "modelPrepare"->"/v1/autonomous/model-prepare"
                "modelDispatch"->"/v1/autonomous/model-dispatch"
                "workerAvailability"->"/v1/aai/availability"
                "deliverables"->"/v1/aai/deliverables"
                "modelHistory"->"/v1/autonomous/model-history"
                "modelReleases"->"/v1/autonomous/model-releases"
                "localRoutes"->"/v1/local/routes"
                "hostedRoutes"->"/v1/gemini/routes"
                "billing"->"/v1/billing"
                "entitlements"->"/v1/entitlements"
                "library"->"/v1/library"
                "agent"->"/v1/local/runs"
                "workflow"->"/v1/workflows"
                "schedules"->"/v1/workflow-schedules"
                "orcid"->"/v1/orcid-profile"
                "github"->"/v1/github-profile"
                "connectors"->"/v1/connectors"
                "training"->"/v1/training"
                "knowledgeLifecycle"->"/v1/knowledge-lifecycle"
                "limits"->"/v1/execution-policy"
                "statements"->"/v1/workspace-statement"
                else->error("Unsupported command")
            }
            if(kind in listOf("github","orcid")){
                val allowed=if(kind=="github")listOf("status","repositories","sync","enable_sync","disable_sync","disconnect") else listOf("status","works","disconnect")
                require(body.getString("operation") in allowed)
            }
            contextPost(path,bearer,body.put("workspace_id",workspace))
        }
    }

    suspend fun artifactRequest(workspace:String,actor:String,values:JSONObject):JSONObject = withContext(Dispatchers.IO) {
        mutex.withLock {
            val bearer=access()
            val current=JSONObject(request(endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user"),
                bearer=bearer,key=publicKey())).getString("id")
            require(current==actor)
            val body=values.put("workspace_id",workspace).put("kind","artifact")
            val result=JSONObject(request(endpoint(BuildConfig.API_ORIGIN,"/v1/library"),"POST",bearer,body=body))
            require(result.getString("actor_id")==actor && result.getString("workspace_id")==workspace)
            result
        }
    }

    suspend fun approvals(workspace: String): List<ShareApproval> = withContext(Dispatchers.IO) {
        mutex.withLock {
            val rows=JSONArray(approvalRequest(workspace,JSONObject().put("operation","list")))
            require(rows.length()<=50)
            (0 until rows.length()).map{decodeApproval(rows.getJSONObject(it),workspace)}.also{require(it.map{row->row.id}.toSet().size==it.size)}
        }
    }
    suspend fun requestShare(workspace:String,id:String,document:String,actor:String): ShareApproval = withContext(Dispatchers.IO) {
        mutex.withLock {
            decodeApproval(JSONObject(approvalRequest(workspace,JSONObject().put("operation","request").put("id",UUID.fromString(id).toString())
                .put("document_id",UUID.fromString(document).toString()))),workspace).also{
                require(it.id==id && it.document==document && it.requester==actor)
            }
        }
    }
    suspend fun changeShare(workspace:String,item:ShareApproval,action:String,actor:String): ShareApproval = withContext(Dispatchers.IO) {
        mutex.withLock {
            require(action in setOf("approve","reject","revoke","execute"))
            decodeApproval(JSONObject(approvalRequest(workspace,JSONObject().put("operation",action).put("id",item.id)
                .put("content_digest",item.digest))),workspace).also{
                require(it.id==item.id && it.digest==item.digest && it.document==item.document && it.requester==item.requester &&
                    (if(action in setOf("approve","reject")) it.reviewer==actor && it.requester!=actor else it.requester==actor))
            }
        }
    }
    suspend fun unlockDraft(workspace:String):String?=withContext(Dispatchers.IO){
        mutex.withLock{
            unlockedDraft=null
            val id=UUID.fromString(workspace).toString()
            val bearer=access()
            val identityURL=endpoint(BuildConfig.SUPABASE_ORIGIN,"/auth/v1/user")
            val apiURL=endpoint(BuildConfig.API_ORIGIN,"/v1/workspaces")
            val actor=UUID.fromString(JSONObject(request(identityURL,bearer=bearer,key=publicKey())).getString("id")).toString()
            val rows=JSONObject(request(apiURL,bearer=bearer)).getJSONArray("workspaces")
            require(rows.length()<=1000)
            val matching=(0 until rows.length()).map{rows.getJSONObject(it)}.filter{it.getString("workspace_id")==id}
            require(matching.size==1)
            val member=matching.single()
            require(member.getString("status")=="active"&&member.getString("role") in setOf("owner","admin","manager","member")&&
                (member.optJSONObject("workspaces")?.getString("id")?:id)==id)
            val scope=DraftScope(actor,id,apiURL.toExternalForm(),identityURL.toExternalForm())
            val text=drafts.load(scope)
            unlockedDraft=scope
            text
        }
    }
    suspend fun saveDraft(workspace:String,text:String)=withContext(Dispatchers.IO){
        mutex.withLock{
            val scope=checkNotNull(unlockedDraft)
            require(session!=null&&scope.workspace==UUID.fromString(workspace).toString())
            drafts.save(scope,text)
        }
    }
    suspend fun clearDraft(workspace:String)=withContext(Dispatchers.IO){
        mutex.withLock{
            val scope=checkNotNull(unlockedDraft)
            require(session!=null&&scope.workspace==UUID.fromString(workspace).toString())
            drafts.clear(scope)
        }
    }
    private suspend fun <T> providerCall(block:(String)->T):T = withContext(Dispatchers.IO) {
        val bearer=mutex.withLock { access() }
        val result=block(bearer)
        mutex.withLock { check(session?.access==bearer) }
        result
    }

    private fun receiptPage(reply:JSONObject):ProviderReceipts {
        val values=reply.getJSONArray("receipts")
        require(values.length()<=100)
        val receipts=List(values.length()){values.getJSONObject(it)}
        val next=reply.opt("next") as? String
        require(next==null || (receipts.size==100 && receipts.last().getString("id")==next))
        return ProviderReceipts(receipts,next)
    }

    suspend fun personalUsage(before:String?) = providerCall { bearer ->
        val value=if(before==null)
            request(endpoint(BuildConfig.API_ORIGIN,"/v1/providers/usage"),"GET",bearer)
        else request(endpoint(BuildConfig.API_ORIGIN,"/v1/providers/usage/page"),"POST",bearer,
            body=JSONObject().put("before",UUID.fromString(before).toString()))
        receiptPage(JSONObject(value))
    }

    suspend fun personalProviders(workspace: String) = providerCall { bearer ->
        val token = bearer
        fun read(route: String) = JSONObject(request(
            endpoint(BuildConfig.API_ORIGIN, "/v1/providers/$route", if (route=="models") "workspace_id=${UUID.fromString(workspace)}" else null), "GET", token))
        fun rows(route: String, field: String): List<JSONObject> {
            val values = read(route).getJSONArray(field)
            return List(values.length()) { values.getJSONObject(it) }
        }
        val policy = read("policy").getJSONObject("policy")
        val providers=policy.optJSONArray("allowed_providers")?:JSONArray()
        val allowed=List(providers.length()){providers.getString(it)}.intersect(paidChoices.toSet())
        val page=receiptPage(read("usage"))
        PersonalProviderReport(
            UserProviderPolicyState(policy.getString("default_mode"), policy.getBoolean("paid_enabled"),
                false, policy.optString("daily_spend_limit_usd", "0"), policy.optString("monthly_spend_limit_usd", "0"),
                allowed,policy.opt("updated_at") as? String,
                policy.optJSONObject("compatible_destination")?.getString("origin"),
                policy.optJSONObject("compatible_destination")?.getString("revision"),
                if(policy.isNull("daily_token_limit")) "" else policy.getString("daily_token_limit"),
                if(policy.isNull("monthly_token_limit")) "" else policy.getString("monthly_token_limit")),
            rows("byok", "credentials"), page.receipts, rows("models", "models"),page.next)
    }

    suspend fun revokePersonalKey(id: String) = providerCall { bearer ->
        request(endpoint(BuildConfig.API_ORIGIN, "/v1/providers/byok/${UUID.fromString(id)}"), "DELETE", bearer)
    }

    suspend fun personalChat(workspace: String, model: JSONObject, prompt: String,requestId:UUID,comparison:Boolean) = providerCall { bearer ->
        val body = JSONObject().apply {
            put("workspace_id", workspace)
            put("provider_key", model.getString("provider_key"))
            put("model_id", model.getString("model_id"))
            put("max_tokens", minOf(256,model.optInt("max_output_tokens",256)))
            put("messages", JSONArray().put(JSONObject().put("role", "user").put("content", prompt)))
            put("request_id", requestId.toString())
            put("comparison",comparison)
            put("paid_consent", model.has("maximum_cost_usd"))
            if (model.has("maximum_cost_usd")) put("maximum_cost_usd", model.getDouble("maximum_cost_usd"))
        }
        val reply = JSONObject(request(endpoint(BuildConfig.API_ORIGIN, "/v1/providers/chat"),
            "POST", bearer, body = body, totalDeadlineMillis = 80_000))
        require(reply.getString("provider_key")==body.getString("provider_key") &&
                reply.getString("model_id")==body.getString("model_id"))
        val finish = reply.getString("finish_reason")
        require(finish=="stop" || finish=="length")
        reply.getString("content") + (if (finish=="length") "\n\nOutput limit reached. The response is incomplete." else "") +
            "\n"+reply.getString("output_tokens")+" output tokens · USD "+reply.getString("cost_usd")+
            "\nReceipt "+UUID.fromString(reply.getString("receipt_id"))
    }

    suspend fun saveProviderPolicy(
        defaultMode: String,
        paidEnabled: Boolean,
        explicitConsent: Boolean,
        dailyLimitUsd: Double,
        monthlyLimitUsd: Double,
        allowed:Set<String>,
        revision:String?,dailyTokens:Long?,monthlyTokens:Long?,
    ): String = providerCall { bearer ->
        val body = JSONObject().apply {
            put("expected_updated_at",revision?:JSONObject.NULL)
            put("default_mode", defaultMode)
            put("paid_enabled", paidEnabled)
            put("explicit_consent", explicitConsent)
            put("allow_fallback_to_paid", false)
            put("daily_spend_limit_usd", dailyLimitUsd)
            put("monthly_spend_limit_usd", monthlyLimitUsd)
            put("daily_token_limit",dailyTokens?:JSONObject.NULL)
            put("monthly_token_limit",monthlyTokens?:JSONObject.NULL)
            val providers = mutableListOf("local_llama_cpp", "gemini_free")
            if (paidEnabled) providers.addAll(allowed)
            put("allowed_providers", JSONArray(providers))
        }
        request(endpoint(BuildConfig.API_ORIGIN, "/v1/providers/policy"), "PUT", bearer, body = body)
    }

    suspend fun savePersonalByok(
        providerKey: String,
        label: String,
        apiKey: String,
        isPaid: Boolean,
        destinationRevision:String?,
    ): String = providerCall { bearer ->
        val body = JSONObject().apply {
            if(providerKey=="compatible")put("destination_revision",requireNotNull(destinationRevision))
            put("provider_key", providerKey)
            put("label", label.ifBlank { "$providerKey key" })
            put("api_key", apiKey)
            put("is_paid", isPaid)
        }
        request(endpoint(BuildConfig.API_ORIGIN, "/v1/providers/byok"), "POST", bearer, body = body)
    }

    suspend fun signOut() = withContext(Dispatchers.IO) {
        mutex.withLock {
            val old = session
            session = null
            unlockedDraft=null
            store.clear()
            drafts.clearAll()
            if (old != null) runCatching {
                request(endpoint(BuildConfig.SUPABASE_ORIGIN, "/auth/v1/logout", "scope=local"),
                    "POST", old.access, publicKey())
            }
            Unit
        }
    }
}

data class HostedEffectCapacity(val revision:Int,val enforced:Boolean,val status:String,
    val validUntil:String?,val claimed:Long,val uncertain:Long)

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
fun TrainingPanel(api:NativeApi,workspace:Workspace,foreground:Boolean,onBack:()->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace.id){Any()};val currentOwner by rememberUpdatedState(owner)
    val inForeground by rememberUpdatedState(foreground)
    var request by remember(owner){mutableStateOf<Job?>(null)}
    var requestEpoch by remember(owner){mutableStateOf(Any())}
    var actor by remember(owner){mutableStateOf<String?>(null)}
    var report by remember(owner){mutableStateOf<JSONObject?>(null)}
    var review by remember(owner){mutableStateOf<JSONObject?>(null)}
    var consent by remember(owner){mutableStateOf(false)}
    var change by remember(owner){mutableStateOf<JSONObject?>(null)}
    var changeAction by remember(owner){mutableStateOf("cancel")}
    var changeConsent by remember(owner){mutableStateOf(false)}
    var recovery by remember(owner){mutableStateOf<String?>(null)}
    var knownJob by remember(owner){mutableStateOf("")}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    val canStart=workspace.role in listOf("owner","admin")
    val unreleased=report?.let{trainingRows(it.getJSONArray("jobs")).any{job->job.getBoolean("release_unconfirmed")||job.getString("state")=="reconciliation_required"}}?:false
    fun cancelRead(){request?.cancel();request=null;requestEpoch=Any();busy=false;review=null;consent=false;change=null;changeConsent=false
        if(recovery!=null)notice="Request paused with an unconfirmed job. Read the same job before another mutation."}
    DisposableEffect(owner){onDispose{request?.cancel()}}
    LaunchedEffect(foreground){if(!foreground)cancelRead()}
    fun send(action:String,id:String?=null,profile:String?=null,exact:JSONObject?=null){
        if(busy||!foreground)return
        if(action in listOf("review","submit")&&(!canStart||recovery!=null||unreleased))return
        if(action=="submit"&&(!consent||exact==null||exact.getString("job_id")!=id||!trainingTime(exact.getJSONObject("profile").getString("expires_at")).isAfter(Instant.now())))return
        if(action in listOf("cancel","erase")&&(!changeConsent||change?.getString("id")!=id||changeAction!=action||recovery!=null))return
        if(id!=null&&runCatching{UUID.fromString(id).toString()==id}.getOrDefault(false).not()){notice="Use an exact valid job UUID.";return}
        val previousActor=actor;val oldRecovery=recovery;val mutation=action in listOf("submit","cancel","erase")
        val token=Any();requestEpoch=token
        val command=JSONObject().put("action",action).put("consent",action in listOf("submit","erase"))
        if(id!=null)command.put("id",id)
        if(profile!=null)command.put("profile_sha256",profile)
        if(exact!=null)command.put("decision_digest",exact.getString("decision_digest"))
        busy=true;consent=false;changeConsent=false;notice="Reading the authoritative training ledger…"
        if(action!="submit")review=null
        if(mutation){recovery=id;knownJob=id?:""}
        request=scope.launch{
            try{
                val identity=api.approvalIdentity()
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&(previousActor==null||previousActor==identity))
                val raw=api.templateCommand(workspace.id,identity,"training",command)
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground&&api.approvalIdentity()==identity)
                currentCoroutineContext().ensureActive();require(currentOwner===owner&&requestEpoch===token&&inForeground)
                val value=confirmedTraining(raw,workspace.id,identity,command);val jobs=trainingRows(value.getJSONArray("jobs"))
                if(action=="submit"&&exact!=null)require(jobs.single().getString("registry_sha256")==exact.getString("registry_sha256"))
                if(action=="erase")require(!jobs.single().isNull("erase_requested_at"))
                actor=identity;report=value;review=if(action=="submit")null else value.optJSONObject("review");change=null
                if(mutation||(action=="read"&&id==oldRecovery)||(action=="list"&&jobs.any{it.getString("id")==oldRecovery}))recovery=null
                notice=when(action){
                    "review"->"Exact profile and route verified. Review alone does not authorize training."
                    "submit"->"Training request received. Platform approval is required for execution. Read the job for current progress; its output remains inactive."
                    "cancel"->"Cancellation request returned the current durable state. Unconfirmed process release continues to hold capacity."
                    "erase"->"Erasure request confirmed. Physical cleanup and unresolved holds remain visible until settled."
                    else->"Current caller-scoped profiles and retained job evidence loaded."
                }
            }catch(error:CancellationException){throw error}
            catch(_:Exception){if(currentOwner===owner&&requestEpoch===token){review=null;change=null;report=null
                notice=if(mutation)"Mutation outcome unconfirmed. Read the same job before another submission. No mutation was retried."
                    else "Training data is unavailable or the session changed. Read the same job or current list before continuing."
            }}finally{if(currentOwner===owner&&requestEpoch===token){busy=false;request=null}}
        }
    }
    LaunchedEffect(owner){send("list")}
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),verticalArrangement=Arrangement.spacedBy(10.dp)){
        Text("My training requests",style=MaterialTheme.typography.headlineSmall)
        OutlinedButton(onBack){Text("Back to workspace")}
        Text("Review a fixed operator-registered model and dataset profile before submitting a training request. Execution requires platform approval. Activation, promotion, rollback and retirement remain separate operator decisions.")
        if(!canStart)Text("New training requires an authorized owner or administrator. Current authorized job reads, cancellation and erasure remain available.")
        if(unreleased)Text("A returned job still has unconfirmed process release or requires reconciliation. Read its existing attempt before reviewing another training job.")
        Button({send("list")},enabled=!busy&&foreground){Text("Read registered profiles and jobs")}
        OutlinedTextField(knownJob,{knownJob=it},label={Text("Existing training job UUID")},modifier=Modifier.fillMaxWidth(),enabled=!busy)
        OutlinedButton({send("read",knownJob)},enabled=!busy&&foreground&&knownJob.isNotBlank()){Text("Read this exact job")}
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        SelectionContainer{Text(notice)}
        actor?.let{SelectionContainer{Text("Actor $it · Workspace ${workspace.id}")}}
        recovery?.let{id->
            Text("Unconfirmed job $id. Read this same job before another submission or lifecycle mutation. No mutation is automatically retried.")
            Button({send("read",id)},enabled=!busy&&foreground){Text("Read unconfirmed job")}
        }
        report?.let{value->
            Text("Registered profiles",style=MaterialTheme.typography.titleLarge)
            val offers=trainingRows(value.getJSONArray("profiles"))
            if(offers.isEmpty())Text("No currently eligible profile is reported for this actor and workspace. Retained job management remains available when new training is disabled.")
            offers.forEach{offer->
                val profile=offer.getJSONObject("profile")
                TrainingProfileDetails(profile)
                SelectionContainer{Text("Profile SHA-256 ${offer.getString("profile_sha256")}\nRegistry SHA-256 ${offer.getString("registry_sha256")}")}
                Text("Worker observation ${offer.getString("observed_at")} · Cooperative process slot "+if(offer.getBoolean("capacity_available"))"reported available"else"unavailable at that observation")
                Text("This slot report is not physical CPU/GPU utilization and does not authorize training.")
                Button({send("review",UUID.randomUUID().toString(),offer.getString("profile_sha256"))},
                    enabled=!busy&&foreground&&canStart&&recovery==null&&!unreleased&&trainingTime(profile.getString("expires_at")).isAfter(Instant.now())){Text("Review training request")}
                HorizontalDivider()
            }
            Text("My training results",style=MaterialTheme.typography.titleLarge)
            Text("Up to 30 caller-owned retained jobs are listed. Older known jobs can be read by exact ID.")
            val jobs=trainingRows(value.getJSONArray("jobs"));if(jobs.isEmpty())Text("No retained jobs returned.")
            jobs.forEach{job->
                TrainingJobDetails(job)
                Button({send("read",job.getString("id"))},enabled=!busy&&foreground){Text("Read current job")}
                if(job.getString("state") in listOf("queued","running")){
                    OutlinedButton({change=job;changeAction="cancel";changeConsent=false;review=null},enabled=!busy&&foreground&&recovery==null&&!job.getBoolean("cancel_requested")){Text("Review cancellation")}
                }else if(job.isNull("erase_requested_at")){
                    OutlinedButton({change=job;changeAction="erase";changeConsent=false;review=null},enabled=!busy&&foreground&&recovery==null){Text("Review private artifact erasure")}
                }
                HorizontalDivider()
            }
        }
        review?.let{exact->
            Text("Exact training review",style=MaterialTheme.typography.titleLarge)
            TrainingProfileDetails(exact.getJSONObject("profile"))
            SelectionContainer{Text("Job ${exact.getString("job_id")} · Actor ${exact.getString("actor_id")} · Workspace ${exact.getString("workspace_id")}\nDecision digest ${exact.getString("decision_digest")}")}
            TrainingJSON("Complete immutable review and route",exact)
            Row{Checkbox(consent,{consent=it},enabled=!busy&&foreground);Text("Authorize this exact model, dataset, runtime, device, resource ceilings and retention. Do not activate or promote its output.")}
            Button({send("submit",exact.getString("job_id"),exact.getString("profile_sha256"),exact)},enabled=!busy&&foreground&&canStart&&consent&&recovery==null&&!unreleased&&trainingTime(exact.getJSONObject("profile").getString("expires_at")).isAfter(Instant.now())){Text("Submit training request")}
            TextButton({review=null;consent=false},enabled=!busy){Text("Discard training review")}
        }
        change?.let{job->
            Text(if(changeAction=="cancel")"Confirm training cancellation"else"Confirm private artifact erasure",style=MaterialTheme.typography.titleLarge)
            SelectionContainer{Text("Actor $actor · Workspace ${workspace.id} · Job ${job.getString("id")}\nProfile ${job.getString("profile_sha256")} · Last observed fence ${job.getLong("fence")}")}
            Text(if(changeAction=="cancel")"Request cancellation of this exact job. Process occupancy remains held until release is confirmed."
                else "Permanently erase this job's private outputs and profile content. Audit digests and unresolved resource holds remain. No registered model is activated or retired.")
            Row{Checkbox(changeConsent,{changeConsent=it},enabled=!busy&&foreground);Text("Confirm this exact lifecycle request")}
            Button({send(changeAction,job.getString("id"))},enabled=!busy&&foreground&&changeConsent&&recovery==null){Text("Confirm $changeAction")}
            TextButton({change=null;changeConsent=false},enabled=!busy){Text("Keep current job")}
        }
    }
}

@Composable
private fun TrainingProfileDetails(profile:JSONObject){
    Text(profile.getString("model_id")+" · "+profile.getString("mode"),style=MaterialTheme.typography.titleMedium)
    Text("Operator profile ${profile.getString("id")} · ${profile.getString("review_reference")}")
    Text("Model revision ${profile.getString("model_revision")} · Device ${profile.getString("device")}")
    Text("${profile.getInt("epochs")} epochs · Batch ${profile.getInt("batch_size")} · Maximum ${profile.getInt("max_steps")} steps · ${profile.getInt("labels")} labels")
    Text("Ceilings: ${profile.getInt("max_seconds")} seconds, ${profile.getInt("memory_mib")} MiB memory, ${profile.getLong("storage_bytes")} storage bytes")
    Text("Retention ${profile.getInt("retention_hours")} hours · Profile expires ${profile.getString("expires_at")}")
    TrainingJSON("Complete fixed profile, data/model manifests, resume state and runtime",profile)
}
@Composable
private fun TrainingJobDetails(job:JSONObject){
    Text(job.getString("state").replace('_',' ')+" · "+job.getString("id"),style=MaterialTheme.typography.titleMedium)
    Text("Created ${job.getString("created_at")} · Deadline ${job.getString("deadline")} · Retained until ${job.getString("retained_until")}")
    Text("Attempt ${job.getInt("attempt")} · Worker fence ${job.getLong("fence")} · Dispatch fence "+if(job.isNull("dispatch_fence"))"not dispatched"else job.getLong("dispatch_fence").toString())
    Text("Cancellation "+if(job.getBoolean("cancel_requested"))"requested"else"not requested")
    if(!job.isNull("error_code"))Text("Reported error "+job.getString("error_code"))
    if(job.has("platform_review"))Text("Platform review · "+job.getString("platform_review").replace('_',' '))
    Text(if(job.getBoolean("release_unconfirmed"))"Process release unconfirmed: occupied capacity and unresolved holds remain."else"No unconfirmed process release reported.")
    Text("Erasure "+when{!job.isNull("erased_at")->"completed at "+job.getString("erased_at");!job.isNull("erase_requested_at")->"requested at "+job.getString("erase_requested_at")+"; physical cleanup pending";else->"not requested"})
    val receipt=job.optJSONObject("receipt")
    if(receipt!=null){
        Text("Authenticated outcome ${receipt.getString("outcome")} · Supervised wall ${receipt.getLong("elapsed_ms")} ms · Child-process CPU ${receipt.getLong("child_cpu_ms")} ms")
        Text("Storage "+if(receipt.isNull("storage_bytes"))"unavailable; unresolved storage remains held conservatively"else receipt.getLong("storage_bytes").toString()+" bytes")
        trainingRows(receipt.getJSONArray("checkpoints")).forEach{checkpoint->SelectionContainer{Text("Epoch ${checkpoint.getInt("epoch")} · ${checkpoint.getInt("steps")} steps · Manifest ${checkpoint.getString("manifest_sha256")} · Resume state "+if(checkpoint.getBoolean("resumable"))"retained"else"not retained")}}
    }else Text("No retained authenticated completion receipt is available. A reservation does not establish training success.")
    Text("No physical GPU utilization is reported. Compute intervals represent reserved device time. Model activation remains disabled.")
    TrainingJSON("Exact profile, checkpoint receipts and allocation intervals",job)
}
@Composable
private fun TrainingJSON(title:String,value:JSONObject){
    var open by remember(value.toString()){mutableStateOf(false)}
    TextButton({open=!open}){Text(if(open)"Hide $title"else title)}
    if(open)SelectionContainer{Text(value.toString(2),style=MaterialTheme.typography.bodySmall)}
}

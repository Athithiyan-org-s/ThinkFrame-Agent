package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID

private fun generationCurrent(value:String)=OffsetDateTime.parse(value).toInstant().isAfter(Instant.now())
private fun generationScope(value:JSONObject,workspace:String,actor:String,job:String){
    require(value.getString("workspace_id")==workspace&&value.getString("actor_id")==actor&&value.getString("job_id")==job)
}

@Composable
internal fun CaptionRegeneration(api:NativeApi,workspace:String,actor:String,job:String,generatedDigest:String,sourceToken:String,sourceDigest:String,
    streaming:Boolean,enabled:Boolean,onBusy:(Boolean)->Unit,adopted:(JSONObject)->Unit,uncertain:()->Unit,export:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,job,generatedDigest,sourceToken,sourceDigest,streaming){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var request by remember(owner){mutableStateOf<Job?>(null)}
    var candidates by remember(owner){mutableStateOf<JSONObject?>(null)}
    var review by remember(owner){mutableStateOf<JSONObject?>(null)}
    var receipt by remember(owner){mutableStateOf<JSONObject?>(null)}
    var preview by remember(owner){mutableStateOf<Pair<String,ByteArray>?>(null)}
    var confirmed by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var cuePage by remember(owner){mutableStateOf(0)}
    DisposableEffect(owner){onDispose{request?.cancel();preview=null;onBusy(false)}}
    suspend fun current(){
        currentCoroutineContext().ensureActive();require(currentOwner===owner&&api.approvalIdentity()==actor)
        currentCoroutineContext().ensureActive();require(currentOwner===owner)
    }
    fun send(action:String,candidate:JSONObject?=null){
        if(busy||!enabled)return
        val baseline=candidates;val exact=review
        if(action=="review"&&(baseline==null||baseline.getInt("version")>=63||candidate==null))return
        if(action=="adopt"&&(!confirmed||exact==null||!generationCurrent(exact.getString("expires_at"))))return
        val requestId=if(action=="review")UUID.randomUUID().toString() else exact?.getString("request_id")
        busy=true;onBusy(true);confirmed=false;preview=null;notice="Reading independently released caption evidence…"
        if(action!="adopt"){review=null;receipt=null}
        request=scope.launch{
            try{
                current()
                val command=JSONObject().put("operation","caption_regeneration").put("action",action).put("job_id",job).put("consent",action=="adopt")
                if(action!="candidates"){
                    command.put("request_id",requireNotNull(requestId))
                        .put("candidate_job_id",if(action=="review")requireNotNull(candidate).getString("job_id") else requireNotNull(exact).getJSONObject("candidate").getString("job_id"))
                        .put("expected_version",if(action=="review")requireNotNull(baseline).getInt("version") else requireNotNull(exact).getInt("expected_version"))
                        .put("expected_sha256",if(action=="review")requireNotNull(baseline).getString("head_sha256") else requireNotNull(exact).getString("expected_sha256"))
                }
                if(action=="adopt")command.put("decision_digest",requireNotNull(exact).getString("decision_digest"))
                val value=JSONObject(api.templateCommand(workspace,actor,"workflow",command))
                current();generationScope(value,workspace,actor,job)
                if(action=="candidates"){
                    val limits=requireCaptionLimits(value.getJSONObject("limits"),streaming)
                    val entries=captionRows(value.getJSONArray("candidates"));val version=value.getInt("version");val head=value.getInt("head_revision")
                    UUID.fromString(value.getString("source_object"));OffsetDateTime.parse(value.getString("expires_at"))
                    require(value.getString("source_token")==sourceToken&&value.getString("source_sha256")==sourceDigest&&value.getString("generated_sha256")==generatedDigest&&
                        version in 0..64&&head in 0..63&&head<=version&&Regex("^[a-f0-9]{64}$").matches(value.getString("head_sha256"))&&
                        value.getString("source_version").length in 1..256&&value.getString("source_version").all{it.code in 32..126}&&
                        entries.size<=20&&entries.distinctBy{it.getString("job_id")}.size==entries.size)
                    entries.forEach{entry->requireCaptionGeneration(entry,limits);require(entry.getString("job_id")!=job&&
                        entry.getString("source_object")==value.getString("source_object")&&entry.getString("source_version")==value.getString("source_version")&&
                        entry.getString("source_token")==sourceToken&&entry.getString("source_sha256")==sourceDigest)}
                    candidates=value;notice="Retained independently completed caption jobs loaded. No inference was requested."
                }else if(action=="review"){
                    val limits=requireCaptionLimits(value.getJSONObject("limits"),streaming)
                    val selected=value.getJSONObject("candidate");requireCaptionGeneration(selected,limits)
                    val previous=requireNotNull(baseline);val chosen=requireNotNull(candidate);val cues=captionRows(value.getJSONArray("cues"));val artifact=value.getJSONObject("preview")
                    requireCaptionCues(cues,limits)
                    require(limits==requireCaptionLimits(previous.getJSONObject("limits"),streaming))
                    require(value.getString("request_id")==requestId&&requestId!=job&&requestId!=chosen.getString("job_id")&&captionSameGeneration(selected,chosen)&&
                        value.getInt("expected_version")==previous.getInt("version")&&value.getInt("expected_head_revision")==previous.getInt("head_revision")&&
                        value.getString("expected_sha256")==previous.getString("head_sha256")&&value.getString("generated_sha256")==generatedDigest&&
                        selected.getString("source_token")==sourceToken&&selected.getString("source_sha256")==sourceDigest&&
                        Regex("^[a-f0-9]{64}$").matches(value.getString("decision_digest"))&&generationCurrent(value.getString("expires_at"))&&
                        !OffsetDateTime.parse(value.getString("expires_at")).isAfter(OffsetDateTime.parse(selected.getString("expires_at")))&&
                        artifact.getString("format")==chosen.getString("format")&&artifact.getString("sha256")==chosen.getString("sha256")&&artifact.getInt("bytes")==chosen.getInt("bytes"))
                    preview=artifact.getString("filename") to captionArtifactBytes(artifact,chosen.getString("job_id"),0,limits)
                    review=value;cuePage=0;notice="Exact generated track and authenticated artifact loaded. Review the real source timing and model receipt before adoption."
                }else{
                    val reviewed=requireNotNull(exact);val accepted=value.getJSONObject("adoption");val captions=value.getJSONObject("captions")
                    requireCaptionHistory(captions,workspace,actor,job,generatedDigest,sourceToken,sourceDigest,streaming)
                    require(requireCaptionLimits(captions.getJSONObject("limits"),streaming)==requireCaptionLimits(reviewed.getJSONObject("limits"),streaming))
                    val retained=captionRows(captions.getJSONArray("history")).firstOrNull{it.getInt("revision")==accepted.getInt("revision")}
                    require(accepted.getString("request_id")==reviewed.getString("request_id")&&accepted.getString("decision_digest")==reviewed.getString("decision_digest")&&
                        accepted.getString("candidate_job_id")==reviewed.getJSONObject("candidate").getString("job_id")&&accepted.getString("sha256")==reviewed.getJSONObject("candidate").getString("sha256")&&
                        accepted.getInt("revision")==reviewed.getInt("expected_version")+1&&accepted.getInt("revision") in 1..63&&accepted.get("available") is Boolean&&
                        accepted.getBoolean("available")== (retained?.getBoolean("available")?:false))
                    OffsetDateTime.parse(accepted.getString("created_at"))
                    if(retained!=null)require(retained.getString("origin")=="generated"&&retained.getString("sha256")==accepted.getString("sha256")&&
                        retained.getJSONObject("generation").getString("job_id")==accepted.getString("candidate_job_id"))
                    receipt=accepted;review=null;candidates=null;adopted(captions)
                    notice=if(accepted.getBoolean("available"))"Immutable adoption receipt confirmed. The caption panel shows the current server head, which may have advanced after this acceptance."
                        else "Adoption receipt confirmed; the accepted track is now erased or unavailable. Current retained history is shown in the caption panel."
                }
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){review=null;preview=null;candidates=null;if(action=="adopt")uncertain()
                notice=if(action=="adopt")"Adoption outcome unconfirmed. Read current metadata and reload candidates before another exact review. No retry or inference was sent."
                    else "The source, candidate receipt, head or retention changed. Reload candidates before reviewing again. No caption change or inference was requested."
            }}
            finally{if(currentOwner===owner){busy=false;request=null;onBusy(false)}}
        }
    }
    val ready=enabled&&!busy
    Column(verticalArrangement=Arrangement.spacedBy(8.dp)){
        Text("Review independently regenerated caption tracks",style=MaterialTheme.typography.titleMedium)
        Text("Regeneration requires a separately authorized media job for this exact private source version. Adoption uses an independently released caption artifact and measured timing. It never runs a model or verifies subtitle alignment.")
        TextButton({send("candidates")},enabled=ready){Text("Find retained same-source caption jobs")}
        Text(notice)
        candidates?.let{data->
            Text("Target history version ${data.getInt("version")} · Head revision ${data.getInt("head_revision")} · Retention ${data.getString("expires_at")}")
            SelectionContainer{Text("Private source ${data.getString("source_object")} · Version ${data.getString("source_version")}")}
            val entries=captionRows(data.getJSONArray("candidates"))
            if(entries.isEmpty())Text("No eligible independently completed caption job is retained for this source. Create and review a separate caption operation through the existing media controls, then return here.")
            entries.forEach{candidate->
                Text("Generated job "+candidate.getString("job_id"));CaptionGenerationEvidence(candidate)
                OutlinedButton({send("review",candidate)},enabled=ready&&data.getInt("version")<63&&generationCurrent(candidate.getString("expires_at"))){Text("Review this exact generated track")}
            }
            if(data.getInt("version")>=63)Text("The shared edit and adoption limit has been reached. Remaining added caption history can still be erased.")
        }
        review?.let{data->
            Text("Exact generated-track adoption review",style=MaterialTheme.typography.titleSmall)
            CaptionGenerationEvidence(data.getJSONObject("candidate"))
            SelectionContainer{Text("Actor $actor · Workspace $workspace · Target job $job\nExpected version ${data.getInt("expected_version")} · Head revision ${data.getInt("expected_head_revision")}\nHead SHA-256 ${data.getString("expected_sha256")}\nRequest ${data.getString("request_id")}\nReview expires ${data.getString("expires_at")}\nDecision digest ${data.getString("decision_digest")}")}
            val limits=requireCaptionLimits(data.getJSONObject("limits"),streaming)
            val cues=captionRows(data.getJSONArray("cues"))
            Text("Destination caption profile v${limits.version}: ${limits.maxCues} cues, ${limits.maxBytes} bytes, source clock through ${limits.durationMs} ms.")
            Text("Cues ${cuePage*32+1}–${minOf((cuePage+1)*32,cues.size)} of ${cues.size}. Approval binds the complete reviewed track.")
            Row{
                TextButton({cuePage-=1},enabled=ready&&cuePage>0){Text("Previous cues")}
                TextButton({cuePage+=1},enabled=ready&&(cuePage+1)*32<cues.size){Text("Next cues")}
            }
            cues.drop(cuePage*32).take(32).forEach{cue->Text("Cue ${cue.getInt("ordinal")} · Measured ${cue.getInt("start_ms")}–${cue.getInt("end_ms")} ms");SelectionContainer{Text(cue.getString("text"))}}
            preview?.let{(name,bytes)->OutlinedButton({export(name,bytes)},enabled=ready){Text("Export reviewed private $name")}}
            Row{Checkbox(confirmed,{confirmed=it},enabled=ready);Text("Adopt this exact released track, source version, timing and receipt as a new immutable revision. This does not authorize inference.")}
            Button({send("adopt")},enabled=ready&&confirmed&&generationCurrent(data.getString("expires_at"))){Text("Adopt reviewed generated track")}
            TextButton({review=null;preview=null;confirmed=false},enabled=ready){Text("Discard adoption review")}
        }
        receipt?.let{value->
            Text("Immutable adoption receipt",style=MaterialTheme.typography.titleSmall)
            SelectionContainer{Text(value.toString(2))}
            Text(if(value.getBoolean("available"))"The accepted track remains available in current history." else "The accepted track is now erased or unavailable. This does not undo its immutable acceptance receipt.")
        }
    }
}

@Composable
private fun CaptionGenerationEvidence(candidate:JSONObject){
    SelectionContainer{Text("Model ${candidate.getString("model")} · Revision ${candidate.getString("model_revision")} · Device ${candidate.getString("device")}\n"+
        "Registered model SHA-256 ${candidate.getString("model_digest")}\nSource ${candidate.getString("source_object")} · Version ${candidate.getString("source_version")}\n"+
        "Source token ${candidate.getString("source_token")}\nSource SHA-256 ${candidate.getString("source_sha256")}\nGenerated ${candidate.getString("format").uppercase()} · ${candidate.getInt("bytes")} bytes\n"+
        "Artifact SHA-256 ${candidate.getString("sha256")}\nAuthenticated receipt ${candidate.getString("receipt_digest")}\n"+
        "Language "+(captionLanguage(candidate)?.let{"$it (model reported)"}?:"Unspecified")+"\nCreated ${candidate.getString("created_at")} · Expires ${candidate.getString("expires_at")}")}
}

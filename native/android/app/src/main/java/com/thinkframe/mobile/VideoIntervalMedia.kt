package com.thinkframe.mobile

import android.util.Base64
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID

private fun intervalRows(value:JSONObject,key:String):List<JSONObject>{val array=value.getJSONArray(key);return List(array.length()){array.getJSONObject(it)}}
private fun intervalDigest(value:String)=Regex("^[a-f0-9]{64}$").matches(value)
private fun intervalHash(value:ByteArray)=MessageDigest.getInstance("SHA-256").digest(value).joinToString(""){"%02x".format(it)}
private fun intervalBound(value:JSONObject,workspace:String,actor:String,job:String){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("job_id")==job &&
        value.getString("coverage")=="bounded_source_pts_window" && value.getString("understanding")=="sampled_frames_with_ctc_audio" &&
        value.get("full_source_duration_known")==false && value.get("continuous_comprehension")==false && value.get("source_current") is Boolean &&
        value.getInt("window_start_ms")==0 && value.getInt("window_end_ms")==120000 && value.getInt("interval_ms")==20000 && value.getInt("interval_count")==6 &&
        value.getString("state") in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
    UUID.fromString(value.getString("root_id"));require(value.getString("graph_node").matches(Regex("^[a-z][a-z0-9_-]{0,15}$")))
    listOf("graph_digest","source_token","source_sha256").forEach{require(intervalDigest(value.getString(it)))}
    val intervals=intervalRows(value,"intervals")
    require(intervals.size==6 && value.getInt("completed_count")==intervals.count{it.getString("state")=="completed"} &&
        (value.getString("state")!="succeeded" || value.getInt("completed_count")==6 && intervals.all{it.optJSONObject("evidence")?.get("complete")==true}))
    intervals.forEachIndexed{index,interval->
        val attempts=intervalRows(interval,"attempts");val published=attempts.any{it.getString("state")=="published"}
        require(interval.getInt("ordinal")==index+1 && interval.getInt("start_ms")==index*20000 && interval.getInt("end_ms")== (index+1)*20000 &&
            interval.getString("state") in setOf("pending","running","completed","interrupted","exhausted") && attempts.size<=1 &&
            (interval.getString("state")=="completed")==published && (!interval.isNull("evidence"))==published)
        attempts.forEach{attempt->
            UUID.fromString(attempt.getString("id"))
            require(attempt.getInt("attempt")==1 && attempt.getLong("fence") in 1..9007199254740991 && attempt.getString("state") in setOf("started","published","interrupted") &&
                attempt.getString("process_release") in setOf("confirmed","unconfirmed") && (attempt.isNull("elapsed_ms") || attempt.getLong("elapsed_ms") in 0..300000) &&
                attempt.isNull("sha256")==attempt.isNull("bytes") && (attempt.getString("state")=="published")==(!attempt.isNull("sha256") && !attempt.isNull("bytes")))
            if(attempt.getString("state")=="published")require(intervalDigest(attempt.getString("sha256")) && attempt.getInt("bytes") in 44..16384 &&
                !attempt.isNull("finished_at") && !attempt.isNull("elapsed_ms") && attempt.getString("process_release")=="confirmed")
        }
        interval.optJSONObject("evidence")?.let{evidence->
            val state=evidence.getString("audio_state");val count=evidence.getInt("audio_sample_count");val cues=evidence.getInt("cue_count")
            require(evidence.getInt("frame_count") in 0..6 && count in 0..320000 && cues in 0..128 && state in setOf("timed","empty","short","untranscribed") &&
                evidence.get("complete")== (state in setOf("timed","empty")))
            if(evidence.getInt("frame_count")==0)require(evidence.isNull("first_pts_ms") && evidence.isNull("last_pts_ms"))
            else require(evidence.getInt("first_pts_ms")>=interval.getInt("start_ms") && evidence.getInt("last_pts_ms")<interval.getInt("end_ms") &&
                evidence.getInt("last_pts_ms")-evidence.getInt("first_pts_ms")>=(evidence.getInt("frame_count")-1)*4000)
            if(state=="empty")require(count==0 && evidence.isNull("audio_start_sample") && evidence.isNull("audio_end_sample") && cues==0)
            else{
                val start=evidence.getLong("audio_start_sample");val end=evidence.getLong("audio_end_sample")
                require(start>=0 && end<=1920000 && start*1000>=interval.getLong("start_ms")*16000 && end*1000<=interval.getLong("end_ms")*16000 && end>start && end-start==count.toLong())
            }
            require(if(state=="timed")count>=4000 && cues>0 else cues==0)
            require(state!="short" || count<4000);require(state!="untranscribed" || count>=4000)
        }
    }
    value.optJSONObject("export")?.let{artifact->
        val ordinal=artifact.getInt("ordinal")
        require(value.getBoolean("source_current") && ordinal in 1..6 && artifact.getString("source_token")==value.getString("source_token") &&
            artifact.getString("source_sha256")==value.getString("source_sha256") && artifact.getString("mime")=="text/plain" && artifact.getInt("bytes") in 44..8192 &&
            artifact.getString("data").length<=10924 && intervalDigest(artifact.getString("sha256")) && artifact.getString("sha256")==artifact.getString("checkpoint_sha256") &&
            artifact.getString("filename")=="thinkframe-video-part-"+job+"-"+ordinal+".txt" &&
            intervalRows(intervals[ordinal-1],"attempts").any{it.getString("state")=="published" && it.getString("sha256")==artifact.getString("checkpoint_sha256")})
    }
}
private fun sameIntervalSource(previous:JSONObject,current:JSONObject):Boolean{
    if(listOf("root_id","graph_node","graph_digest","source_token","source_sha256","expires_at").any{previous.get(it)!=current.get(it)})return false
    val other=intervalRows(current,"intervals")
    return intervalRows(previous,"intervals").withIndex().all{(index,entry)->index<other.size && listOf("ordinal","start_ms","end_ms").all{entry.get(it)==other[index].get(it)}}
}
private data class IntervalOutput(val bytes:ByteArray,val filename:String,val text:String,val digest:String)

@Composable
fun VideoIntervalMedia(api:NativeApi,workspace:String,actor:String,job:String,enabled:Boolean,export:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope();val owner=remember(api,workspace,actor,job){Any()};val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var output by remember(owner){mutableStateOf<IntervalOutput?>(null)}
    var expanded by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    val ready=enabled && !busy
    fun send(ordinal:Int?=null){
        if(!ready)return
        val previous=view
        val checkpoint=ordinal?.let{number->previous?.let{intervalRows(it,"intervals").firstOrNull{entry->entry.getInt("ordinal")==number}}
            ?.let{intervalRows(it,"attempts").firstOrNull{attempt->attempt.getString("state")=="published"}?.getString("sha256")}}
        if(ordinal!=null && (previous?.getBoolean("source_current")!=true || checkpoint==null))return
        busy=true;output=null
        activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","video_intervals").put("job_id",job).put("action",if(ordinal==null)"read" else "export").put("consent",false)
                if(ordinal!=null)body.put("interval",ordinal)
                val result=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                intervalBound(result,workspace,actor,job);require(previous==null || sameIntervalSource(previous,result))
                var prepared:IntervalOutput?=null
                if(ordinal!=null){
                    val artifact=result.getJSONObject("export")
                    require(artifact.getInt("ordinal")==ordinal && artifact.getString("checkpoint_sha256")==checkpoint)
                    val bytes=Base64.decode(artifact.getString("data"),Base64.NO_WRAP)
                    require(bytes.size==artifact.getInt("bytes") && Base64.encodeToString(bytes,Base64.NO_WRAP)==artifact.getString("data") && intervalHash(bytes)==artifact.getString("sha256"))
                    prepared=IntervalOutput(bytes,artifact.getString("filename"),bytes.decodeToString(throwOnInvalidSequence=true),artifact.getString("sha256"))
                }else require(result.isNull("export"))
                if(currentOwner!==owner)return@launch
                view=result;output=prepared;notice=if(ordinal==null)"Current parent state and durable interval progress loaded." else "Private interval text verified against its exact published checkpoint."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){view=null;output=null;notice="Interval progress or export unavailable for this source and session. Read current parent jobs before continuing."}}
            finally{if(currentOwner===owner){busy=false;activeRequest=null}}
        }
    }
    TextButton({expanded=!expanded}){Text("Sampled video interval progress and private exports")}
    if(!expanded)return
    Text("This independently reviewed operation covers a fixed source presentation-time window from 0–120 seconds in six adjacent intervals. It samples up to six frames per interval and retains measured extracted audio clocks with generated CTC evidence. Full-file duration is unknown. These observations do not establish continuous video comprehension.")
    TextButton({send()},enabled=ready){Text("Read durable interval progress")};Text(notice)
    view?.let{current->
        Text("Parent state: "+current.getString("state")+" · Published intervals "+current.getInt("completed_count")+"/6 · Expires "+current.getString("expires_at")+". Published partials do not establish parent success.")
        if(!current.getBoolean("source_current"))Text("Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.")
        SelectionContainer{Text("Root "+current.getString("root_id")+" · Node "+current.getString("graph_node")+" · Graph "+current.getString("graph_digest")+" · Source version "+current.getString("source_token")+" · Source SHA-256 "+current.getString("source_sha256"))}
        intervalRows(current,"intervals").forEach{entry->
            val ordinal=entry.getInt("ordinal")
            Text("Interval "+ordinal+" · "+entry.getString("state"),style=MaterialTheme.typography.titleMedium)
            Text("Immutable source PTS range ["+entry.getInt("start_ms")+", "+entry.getInt("end_ms")+") ms")
            entry.optJSONObject("evidence")?.let{evidence->
                Text("Observed frames: "+evidence.getInt("frame_count")+". First PTS: "+(if(evidence.isNull("first_pts_ms"))"not observed" else evidence.getInt("first_pts_ms").toString()+" ms")+"; last PTS: "+(if(evidence.isNull("last_pts_ms"))"not observed" else evidence.getInt("last_pts_ms").toString()+" ms"))
                Text("Audio state: "+evidence.getString("audio_state")+" · "+evidence.getInt("audio_sample_count")+" decoded samples at 16000 Hz · Generated cues "+evidence.getInt("cue_count"))
                Text("Source sample range: "+(if(evidence.isNull("audio_start_sample"))"unavailable" else "["+evidence.getInt("audio_start_sample")+", "+evidence.getInt("audio_end_sample")+")"))
                Text(if(evidence.getBoolean("complete"))"This interval satisfies its bounded evidence contract." else "This checkpoint remains partial. Short or untranscribed audio cannot establish complete parent success.")
                Text("CTC timing is relative to measured extracted PCM; subtitle alignment is not independently verified.")
            }?:Text("No interval evidence has been published.")
            val attempts=intervalRows(entry,"attempts")
            if(attempts.isEmpty())Text("No interval attempt has been admitted.")
            attempts.forEach{attempt->
                Text("Attempt "+attempt.getInt("attempt")+" · "+attempt.getString("state")+" · fence "+attempt.getLong("fence"))
                Text("Observed elapsed wall time: "+(if(attempt.isNull("elapsed_ms"))"not reported" else attempt.getLong("elapsed_ms").toString()+" ms")+". This does not measure CPU utilization.")
                Text("Process release: "+attempt.getString("process_release")+(if(attempt.getString("process_release")=="unconfirmed")". Processing resource holds remain unresolved." else ". Child process release is confirmed."))
                SelectionContainer{Text(attempt.toString(2))}
            }
            if(current.getBoolean("source_current") && entry.getString("state")=="completed")TextButton({send(ordinal)},enabled=ready){Text("Prepare private text for interval "+ordinal)}
        }
        Text("Use parent job controls to cancel remaining work or erase retained outputs. Final private text requires parent success. Video interval evidence is not an editable caption track.")
    }
    output?.let{artifact->
        SelectionContainer{Text("Exact checkpoint SHA-256 "+artifact.digest+"\n"+artifact.text)}
        Button({export(artifact.filename,artifact.bytes)},enabled=ready){Text("Save "+artifact.filename)}
        TextButton({output=null}){Text("Close private export")}
    }
}

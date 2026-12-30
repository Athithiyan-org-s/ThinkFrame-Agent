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

private fun streamingRows(value:JSONObject,key:String):List<JSONObject>{val array=value.getJSONArray(key);return List(array.length()){array.getJSONObject(it)}}
private fun streamingDigest(value:String)=Regex("^[a-f0-9]{64}$").matches(value)
private fun streamingHash(bytes:ByteArray)=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it)}
private fun validateStreaming(value:JSONObject,workspace:String,actor:String,job:String){
    require(value.getString("schema")=="thinkframe.streaming-captions.v2" && value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("job_id")==job &&
        value.getString("origin")=="generated" && value.getString("timing")=="ctc_source_sample_offsets" && value.get("source_current") is Boolean &&
        value.getString("state") in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
    UUID.fromString(value.getString("root_id"))
    require(Regex("^[a-z][a-z0-9_-]{0,15}$").matches(value.getString("graph_node")))
    listOf("graph_digest","grant_digest","source_token","source_sha256").forEach{require(streamingDigest(value.getString(it)))}
    val rate=value.getLong("sample_rate");val frames=value.getLong("frame_count");val count=value.getInt("chunk_count")
    val channels=value.getLong("channels");val width=value.getLong("sample_width")
    require(rate in 8000..48000 && frames>20*rate && frames<=600*rate && value.getLong("duration_ms")==frames*1000/rate && count in 2..30 &&
        channels in 1..2 && width in 1..4 && value.getLong("source_bytes") in 44..33554432 && value.getInt("completion_seconds") in 60..3060 &&
        value.getInt("completion_seconds")>=count*100+60 && !java.time.OffsetDateTime.parse(value.getString("deadline")).isAfter(java.time.OffsetDateTime.parse(value.getString("expires_at"))))
    val maximumFrames=minOf(20*rate,(4194304-44)/(channels*width))
    require(count.toLong()==(frames+maximumFrames-1)/maximumFrames)
    val chunks=streamingRows(value,"chunks")
    require(chunks.size==count && value.getInt("completed_count")==chunks.count{it.getString("state")=="completed"} &&
        (value.getString("state")!="succeeded" || value.getInt("completed_count")==count))
    chunks.forEachIndexed{index,chunk->
        require(chunk.getLong("start_sample")>=0 && chunk.getLong("end_sample")<=frames && chunk.getLong("end_sample")>chunk.getLong("start_sample"))
        val pcmBytes=(chunk.getLong("end_sample")-chunk.getLong("start_sample"))*channels*width
        require(chunk.getInt("ordinal")==index+1 && chunk.getLong("start_sample")==index*frames/count && chunk.getLong("end_sample")== (index+1)*frames/count &&
            chunk.getLong("end_sample")>chunk.getLong("start_sample") && chunk.getLong("end_sample")-chunk.getLong("start_sample")<=maximumFrames &&
            chunk.getLong("input_bytes") in 44..4194304 && chunk.getLong("input_bytes")==44+pcmBytes+(pcmBytes and 1L) &&
            streamingDigest(chunk.getString("input_sha256")) && chunk.getString("state") in setOf("pending","running","completed","interrupted","exhausted"))
        val attempts=streamingRows(chunk,"attempts")
        require(attempts.size<=1 && attempts.map{it.getString("id")}.toSet().size==attempts.size && attempts.count{it.getString("state")=="published"}<=1 &&
            (chunk.getString("state")=="completed")==attempts.any{it.getString("state")=="published"})
        attempts.forEachIndexed{offset,attempt->
            UUID.fromString(attempt.getString("id"))
            java.time.OffsetDateTime.parse(attempt.getString("started_at"))
            if(!attempt.isNull("finished_at"))java.time.OffsetDateTime.parse(attempt.getString("finished_at"))
            val published=attempt.getString("state")=="published"
            require(attempt.getInt("attempt")==1 && offset==0 && attempt.getLong("fence") in 1..9007199254740991 &&
                attempt.getString("state") in setOf("started","published","interrupted") &&
                attempt.getString("process_release") in setOf("confirmed","unconfirmed") &&
                (attempt.isNull("elapsed_ms") || attempt.getLong("elapsed_ms") in 0..100000) &&
                attempt.isNull("sha256")==attempt.isNull("bytes") && published==(!attempt.isNull("sha256") && !attempt.isNull("bytes")))
            if(published)require(streamingDigest(attempt.getString("sha256")) && attempt.getInt("bytes") in 44..16384 &&
                !attempt.isNull("finished_at") && !attempt.isNull("elapsed_ms") && attempt.getString("process_release")=="confirmed")
        }
    }
    value.optJSONObject("export")?.let{artifact->
        val ordinal=artifact.getInt("ordinal");val format=artifact.getString("format")
        require(value.getBoolean("source_current") && ordinal in 1..count && format in setOf("srt","vtt") &&
            artifact.getString("source_token")==value.getString("source_token") && artifact.getString("source_sha256")==value.getString("source_sha256") &&
            artifact.getString("mime")==if(format=="srt")"application/x-subrip" else "text/vtt")
        require(artifact.getString("filename")=="thinkframe-caption-part-"+job+"-"+ordinal+"."+format &&
            artifact.getInt("bytes") in 44..16384 && artifact.getString("data").length<=21848 && streamingDigest(artifact.getString("sha256")) &&
            streamingRows(chunks[ordinal-1],"attempts").any{it.getString("state")=="published" && it.getString("sha256")==artifact.getString("checkpoint_sha256")})
    }
}
private fun sameStreamingSource(previous:JSONObject,current:JSONObject):Boolean{
    if(listOf("root_id","graph_node","graph_digest","grant_digest","source_token","source_sha256","source_bytes","sample_rate","channels","sample_width","frame_count","chunk_count","completion_seconds","deadline","expires_at").any{previous.get(it)!=current.get(it)})return false
    val other=streamingRows(current,"chunks")
    return streamingRows(previous,"chunks").withIndex().all{(index,chunk)->index<other.size &&
        listOf("ordinal","start_sample","end_sample","input_bytes","input_sha256").all{chunk.get(it)==other[index].get(it)}}
}
private data class StreamingOutput(val bytes:ByteArray,val filename:String,val text:String,val receipt:String)

@Composable
fun StreamingCaptionMedia(api:NativeApi,workspace:String,actor:String,job:String,enabled:Boolean,export:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,job){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var output by remember(owner){mutableStateOf<StreamingOutput?>(null)}
    var expanded by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    val ready=enabled && !busy
    fun send(ordinal:Int?=null,format:String?=null){
        if(!ready)return
        val previous=view
        val checkpoint=ordinal?.let{number->previous?.let{streamingRows(it,"chunks").firstOrNull{chunk->chunk.getInt("ordinal")==number}}
            ?.let{streamingRows(it,"attempts").firstOrNull{attempt->attempt.getString("state")=="published"}?.getString("sha256")}}
        if(ordinal!=null && (previous?.getBoolean("source_current")!=true || checkpoint==null || format==null))return
        busy=true;output=null
        activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","streaming_captions").put("job_id",job).put("action",if(ordinal==null)"read" else "export").put("consent",false)
                if(ordinal!=null)body.put("chunk",ordinal).put("format",format)
                val result=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                validateStreaming(result,workspace,actor,job)
                require(previous==null || sameStreamingSource(previous,result))
                var prepared:StreamingOutput?=null
                if(ordinal!=null){
                    val artifact=result.getJSONObject("export")
                    require(artifact.getInt("ordinal")==ordinal && artifact.getString("format")==format && artifact.getString("checkpoint_sha256")==checkpoint)
                    val bytes=Base64.decode(artifact.getString("data"),Base64.NO_WRAP)
                    require(bytes.size==artifact.getInt("bytes") && Base64.encodeToString(bytes,Base64.NO_WRAP)==artifact.getString("data") && streamingHash(bytes)==artifact.getString("sha256"))
                    prepared=StreamingOutput(bytes,artifact.getString("filename"),bytes.decodeToString(throwOnInvalidSequence=true),artifact.getString("checkpoint_sha256")+" · "+artifact.getString("sha256"))
                }else require(result.isNull("export"))
                if(currentOwner!==owner)return@launch
                view=result;output=prepared
                notice=if(ordinal==null)"Current parent state and durable checkpoints loaded." else "Private partial export verified against its checkpoint and converted output receipt."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){view=null;output=null;notice="Progress or export unavailable for this source and session. Read current jobs before continuing."}}
            finally{if(currentOwner===owner){busy=false;activeRequest=null}}
        }
    }
    TextButton({expanded=!expanded}){Text("Streaming PCM caption progress and partial exports")}
    if(!expanded)return
    Text("Independently reviewed private WAV/AIFF PCM over 20 seconds and up to 10 minutes, within 32 MiB. At most 30 source ranges each contain no more than 20 seconds and 4 MiB of normalized PCM. Each range has one fenced attempt; partial publication does not establish parent success.")
    TextButton({send()},enabled=ready){Text("Read durable chunk progress")}
    Text(notice)
    view?.let{current->
        val rate=current.getLong("sample_rate")
        Text("Parent state: "+current.getString("state")+" · Published chunks "+current.getInt("completed_count")+"/"+current.getInt("chunk_count")+" · Expires "+current.getString("expires_at"))
        Text("Reviewed completion window: "+current.getInt("completion_seconds")+" seconds · Deadline "+current.getString("deadline")+" · Private source "+current.getLong("source_bytes")+" bytes · "+current.getInt("channels")+" channels · "+current.getInt("sample_width")+" bytes per sample")
        Text("Source "+current.getLong("frame_count")+" samples at "+rate+" Hz · Duration "+current.getLong("duration_ms")+" ms. Generated CTC times use decoded source sample offsets; subtitle alignment is not independently verified.")
        if(!current.getBoolean("source_current"))Text("Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.")
        SelectionContainer{Text("Root "+current.getString("root_id")+" · Node "+current.getString("graph_node")+" · Grant "+current.getString("grant_digest")+" · Graph "+current.getString("graph_digest")+" · Source version "+current.getString("source_token")+" · Source SHA-256 "+current.getString("source_sha256"))}
        streamingRows(current,"chunks").forEach{chunk->
            val ordinal=chunk.getInt("ordinal")
            Text("Chunk "+ordinal+" · "+chunk.getString("state"),style=MaterialTheme.typography.titleMedium)
            Text("Immutable sample range ["+chunk.getLong("start_sample")+", "+chunk.getLong("end_sample")+") · Source interval "+(chunk.getLong("start_sample")*1000/rate)+"–"+(chunk.getLong("end_sample")*1000/rate)+" ms")
            SelectionContainer{Text("Normalized PCM "+chunk.getLong("input_bytes")+" bytes · Input SHA-256 "+chunk.getString("input_sha256"))}
            val attempts=streamingRows(chunk,"attempts")
            if(attempts.isEmpty())Text("No chunk attempt has been admitted.")
            attempts.forEach{attempt->
                Text("Attempt "+attempt.getInt("attempt")+" · "+attempt.getString("state")+" · fence "+attempt.getLong("fence"))
                Text("Observed wall time: "+(if(attempt.isNull("elapsed_ms"))"Not reported" else attempt.getLong("elapsed_ms").toString()+" ms")+". This is not measured CPU utilization.")
                Text("Process release: "+attempt.getString("process_release")+(if(attempt.getString("process_release")=="unconfirmed")". Processing resource holds remain unresolved." else ". Child process release is confirmed."))
                SelectionContainer{Text(attempt.toString(2))}
            }
            if(current.getBoolean("source_current") && chunk.getString("state")=="completed"){
                TextButton({send(ordinal,"srt")},enabled=ready){Text("Prepare private SRT for chunk "+ordinal)}
                TextButton({send(ordinal,"vtt")},enabled=ready){Text("Prepare private WebVTT for chunk "+ordinal)}
            }
        }
        Text("Use parent job controls to cancel remaining work or erase retained outputs. The final artifact requires parent success. Published partials retain their source access and retention boundaries.")
    }
    output?.let{artifact->
        SelectionContainer{Text("Verified checkpoint and converted export: "+artifact.receipt+"\n"+artifact.text)}
        Button({export(artifact.filename,artifact.bytes)},enabled=ready){Text("Save "+artifact.filename)}
        TextButton({output=null}){Text("Close partial export")}
    }
}

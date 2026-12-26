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

private fun longformRows(value:JSONObject,key:String):List<JSONObject>{val array=value.getJSONArray(key);return List(array.length()){array.getJSONObject(it)}}
private fun longformDigest(value:String)=Regex("^[a-f0-9]{64}$").matches(value)
private fun longformHash(bytes:ByteArray)=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it)}
private fun validateLongform(value:JSONObject,workspace:String,actor:String,job:String){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("job_id")==job &&
        value.getString("origin")=="generated" && value.getString("timing")=="ctc_source_sample_offsets" && value.get("source_current") is Boolean &&
        value.getString("state") in setOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
    UUID.fromString(value.getString("root_id"))
    require(Regex("^[a-z][a-z0-9_-]{0,15}$").matches(value.getString("graph_node")))
    listOf("graph_digest","source_token","source_sha256").forEach{require(longformDigest(value.getString(it)))}
    val rate=value.getLong("sample_rate");val frames=value.getLong("frame_count");val count=value.getInt("chunk_count")
    require(rate in 8000..48000 && frames>20*rate && frames<=120*rate && value.getLong("duration_ms")==frames*1000/rate && count in 2..6)
    val chunks=longformRows(value,"chunks")
    require(chunks.size==count && value.getInt("completed_count")==chunks.count{it.getString("state")=="completed"} &&
        (value.getString("state")!="succeeded" || value.getInt("completed_count")==count))
    chunks.forEachIndexed{index,chunk->
        require(chunk.getInt("ordinal")==index+1 && chunk.getLong("start_sample")==index*frames/count && chunk.getLong("end_sample")== (index+1)*frames/count &&
            chunk.getLong("end_sample")>chunk.getLong("start_sample") && chunk.getLong("end_sample")-chunk.getLong("start_sample")<=20*rate &&
            longformDigest(chunk.getString("input_sha256")) && chunk.getString("state") in setOf("pending","running","completed","interrupted","exhausted"))
        val attempts=longformRows(chunk,"attempts")
        require(attempts.size<=2 && attempts.map{it.getString("id")}.toSet().size==attempts.size && attempts.count{it.getString("state")=="published"}<=1 &&
            (chunk.getString("state")=="completed")==attempts.any{it.getString("state")=="published"})
        attempts.forEachIndexed{offset,attempt->
            UUID.fromString(attempt.getString("id"))
            val published=attempt.getString("state")=="published"
            require(attempt.getInt("attempt")==offset+1 && attempt.getLong("fence") in 1..9007199254740991 &&
                attempt.getString("state") in setOf("started","published","interrupted") &&
                attempt.getString("process_release") in setOf("confirmed","unconfirmed") &&
                (attempt.isNull("elapsed_ms") || attempt.getLong("elapsed_ms") in 0..300000) &&
                attempt.isNull("sha256")==attempt.isNull("bytes") && published==(!attempt.isNull("sha256") && !attempt.isNull("bytes")))
            if(published)require(longformDigest(attempt.getString("sha256")) && attempt.getInt("bytes") in 44..16384 &&
                !attempt.isNull("finished_at") && !attempt.isNull("elapsed_ms") && attempt.getString("process_release")=="confirmed")
        }
    }
    value.optJSONObject("export")?.let{artifact->
        val ordinal=artifact.getInt("ordinal");val format=artifact.getString("format")
        require(value.getBoolean("source_current") && ordinal in 1..count && format in setOf("srt","vtt") &&
            artifact.getString("source_token")==value.getString("source_token") && artifact.getString("source_sha256")==value.getString("source_sha256") &&
            artifact.getString("mime")==if(format=="srt")"application/x-subrip" else "text/vtt")
        require(artifact.getString("filename")=="thinkframe-caption-part-"+job+"-"+ordinal+"."+format &&
            artifact.getInt("bytes") in 44..16384 && artifact.getString("data").length<=21848 && longformDigest(artifact.getString("sha256")) &&
            longformRows(chunks[ordinal-1],"attempts").any{it.getString("state")=="published" && it.getString("sha256")==artifact.getString("checkpoint_sha256")})
    }
}
private fun sameLongformSource(previous:JSONObject,current:JSONObject):Boolean{
    if(listOf("root_id","graph_node","graph_digest","source_token","source_sha256","sample_rate","frame_count","chunk_count").any{previous.get(it)!=current.get(it)})return false
    val other=longformRows(current,"chunks")
    return longformRows(previous,"chunks").withIndex().all{(index,chunk)->index<other.size &&
        listOf("ordinal","start_sample","end_sample","input_sha256").all{chunk.get(it)==other[index].get(it)}}
}
private data class LongformOutput(val bytes:ByteArray,val filename:String,val text:String,val receipt:String)

@Composable
fun LongformMedia(api:NativeApi,workspace:String,actor:String,job:String,enabled:Boolean,export:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,job){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var output by remember(owner){mutableStateOf<LongformOutput?>(null)}
    var expanded by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    val ready=enabled && !busy
    fun send(ordinal:Int?=null,format:String?=null){
        if(!ready)return
        val previous=view
        val checkpoint=ordinal?.let{number->previous?.let{longformRows(it,"chunks").firstOrNull{chunk->chunk.getInt("ordinal")==number}}
            ?.let{longformRows(it,"attempts").firstOrNull{attempt->attempt.getString("state")=="published"}?.getString("sha256")}}
        if(ordinal!=null && (previous?.getBoolean("source_current")!=true || checkpoint==null || format==null))return
        busy=true;output=null
        activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","longform_media").put("job_id",job).put("action",if(ordinal==null)"read" else "export").put("consent",false)
                if(ordinal!=null)body.put("chunk",ordinal).put("format",format)
                val result=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                validateLongform(result,workspace,actor,job)
                require(previous==null || sameLongformSource(previous,result))
                var prepared:LongformOutput?=null
                if(ordinal!=null){
                    val artifact=result.getJSONObject("export")
                    require(artifact.getInt("ordinal")==ordinal && artifact.getString("format")==format && artifact.getString("checkpoint_sha256")==checkpoint)
                    val bytes=Base64.decode(artifact.getString("data"),Base64.NO_WRAP)
                    require(bytes.size==artifact.getInt("bytes") && Base64.encodeToString(bytes,Base64.NO_WRAP)==artifact.getString("data") && longformHash(bytes)==artifact.getString("sha256"))
                    prepared=LongformOutput(bytes,artifact.getString("filename"),bytes.decodeToString(throwOnInvalidSequence=true),artifact.getString("checkpoint_sha256")+" · "+artifact.getString("sha256"))
                }else require(result.isNull("export"))
                if(currentOwner!==owner)return@launch
                view=result;output=prepared
                notice=if(ordinal==null)"Current parent state and durable checkpoints loaded." else "Private partial export verified against its checkpoint and converted output receipt."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){view=null;output=null;notice="Progress or export unavailable for this source and session. Read current jobs before continuing."}}
            finally{if(currentOwner===owner){busy=false;activeRequest=null}}
        }
    }
    TextButton({expanded=!expanded}){Text("Long-form caption progress and partial exports")}
    if(!expanded)return
    Text("Independently reviewed WAV/AIFF audio over 20 seconds and up to 120 seconds, within 4 MiB, in at most six bounded chunks. Partial publication does not establish parent success.")
    TextButton({send()},enabled=ready){Text("Read durable chunk progress")}
    Text(notice)
    view?.let{current->
        val rate=current.getLong("sample_rate")
        Text("Parent state: "+current.getString("state")+" · Published chunks "+current.getInt("completed_count")+"/"+current.getInt("chunk_count")+" · Expires "+current.getString("expires_at"))
        Text("Source "+current.getLong("frame_count")+" samples at "+rate+" Hz · Duration "+current.getLong("duration_ms")+" ms. Generated CTC times use decoded source sample offsets; subtitle alignment is not independently verified.")
        if(!current.getBoolean("source_current"))Text("Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.")
        SelectionContainer{Text("Root "+current.getString("root_id")+" · Node "+current.getString("graph_node")+" · Graph "+current.getString("graph_digest")+" · Source version "+current.getString("source_token")+" · Source SHA-256 "+current.getString("source_sha256"))}
        longformRows(current,"chunks").forEach{chunk->
            val ordinal=chunk.getInt("ordinal")
            Text("Chunk "+ordinal+" · "+chunk.getString("state"),style=MaterialTheme.typography.titleMedium)
            Text("Immutable sample range ["+chunk.getLong("start_sample")+", "+chunk.getLong("end_sample")+") · Source interval "+(chunk.getLong("start_sample")*1000/rate)+"–"+(chunk.getLong("end_sample")*1000/rate)+" ms")
            SelectionContainer{Text("Input SHA-256 "+chunk.getString("input_sha256"))}
            val attempts=longformRows(chunk,"attempts")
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

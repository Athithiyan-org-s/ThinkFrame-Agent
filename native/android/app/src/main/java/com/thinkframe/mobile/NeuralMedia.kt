package com.thinkframe.mobile

import android.util.Base64
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID

internal fun neuralExecutionLabel(facts:JSONObject?,job:String):String {
    if(facts==null||facts.optString("job_id")!=job)return "Independent process release information unavailable."
    val fields=listOf("Processing" to "processing_state","Release" to "release_state",
        "Publication" to "publication_state","Settlement" to "settlement_state")
    if(fields.any{facts.opt(it.second) !is String})return "Independent process release information unavailable."
    return fields.joinToString(" · "){it.first+": "+facts.getString(it.second).replace('_',' ')}+
        " · "+facts.optInt("confirmed_attempts")+" of "+facts.optInt("attempts")+" attempts confirmed; "+
        facts.optInt("primary_holds")+" primary and "+facts.optInt("delegated_holds")+" delegated holds retained."+
        (if(facts.optBoolean("reconciliation_required"))" Reconciliation required; native release is not inferred." else "")+
        (when(facts.optString("replacement_state")){"blocked"->" Replacement not authorized.";"review_required"->" Fresh exact replacement review available; not an automatic retry.";else->""})
}

private data class GeneratedPreview(val actor:String,val path:String,val bytes:ByteArray)

@Composable
internal fun NeuralMedia(api:NativeApi,workspace:String,enabled:Boolean,
                        export:(String,ByteArray)->Unit,upload:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    var history by remember(workspace){mutableStateOf<JSONObject?>(null)}
    var preview by remember(workspace){mutableStateOf<GeneratedPreview?>(null)}
    var query by remember(workspace){mutableStateOf("")}
    var prompt by remember(workspace){mutableStateOf("")}
    var source by remember(workspace){mutableStateOf("")}
    var captionSource by remember(workspace){mutableStateOf("")}
    var seed by remember(workspace){mutableStateOf("0")}
    var busy by remember(workspace){mutableStateOf(false)}
    var replacing by remember(workspace){mutableStateOf<String?>(null)}
    var pending by remember(workspace){mutableStateOf<String?>(null)}
    var erasing by remember(workspace){mutableStateOf<String?>(null)}
    var notice by remember(workspace){mutableStateOf("")}
    val ready=!busy && enabled
    fun send(action:String,id:String?=null,route:JSONObject?=null,preset:String?=null,terms:String?=null){
        if(!ready)return
        preview=null;busy=true;erasing=null
        val replacement=replacing
        val text=preset?:prompt
        val number=if(preset==null)seed.toIntOrNull() else 0
        scope.launch {
            try {
                val actor=api.approvalIdentity()
                require(history==null || history?.getString("actor_id")==actor)
                val body=JSONObject().put("operation","neural_media").put("action",action)
                    .put("consent",action=="submit" || action=="erase")
                if(terms!=null)body.put("query",terms)
                var key=id
                if(route!=null){
                    require(number!=null && number>=0 && pending==null)
                    if(replacement!=null)body.put("replaces",replacement)
                    key=UUID.randomUUID().toString()
                    pending=key
                    if(history?.getJSONObject("inputs")?.has(route.getString("family"))==true)body.put("source",source)
                    if(route.getString("family")=="video-understanding"&&captionSource.isNotBlank())body.put("caption_source",captionSource)
                    body.put("prompt",text).put("seed",number).put("route",route)
                }
                if(key!=null)body.put("id",key)
                val data=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                require(data.getString("workspace_id")==workspace && data.getString("actor_id")==actor)
                val models=data.getJSONArray("deployments")
                val jobs=data.getJSONArray("jobs")
                require(models.length()<=16 && jobs.length()<=20)
                repeat(models.length()){require(models.getJSONObject(it).getString("workspace")==workspace)}
                repeat(jobs.length()){
                    val j=jobs.getJSONObject(it)
                    require(j.getString("workspace_id")==workspace && j.getString("actor_id")==actor)
                    UUID.fromString(j.getString("id"))
                }
                if(action=="read"){
                    val job=jobs.getJSONObject(0)
                    val model=job.getJSONObject("route")
                    val receipt=job.getJSONObject("receipt")
                    require(jobs.length()==1 && job.getString("id")==key && job.getString("state")=="succeeded"
                        && receipt.getString("model_digest")==model.getString("digest") && receipt.getInt("seed")==job.getInt("seed")
                        && receipt.getString("revision")==model.getString("revision") && receipt.getString("device")==model.getString("device"))
                    val bytes=Base64.decode(job.getString("data"),Base64.NO_WRAP)
                    require(bytes.size in 44..524288 && bytes.size==receipt.getInt("bytes"))
                    val hash=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it)}
                    require(hash==receipt.getString("sha256"))
                    val ext=mapOf("audio/wav" to "wav","image/png" to "png","video/mp4" to "mp4","text/plain" to "txt","text/vtt" to "vtt","application/x-subrip" to "srt").getValue(receipt.getString("mime"))
                    preview=GeneratedPreview(actor,workspace+"/"+actor+"/"+key+"."+ext,bytes)
                    notice="Digest checked. Private result available."
                } else {
                    if(route!=null){
                        val job=jobs.getJSONObject(0)
                        require(job.getString("id")==key && job.getInt("seed")==number &&
                            job.getJSONObject("route").getString("digest")==route.getString("digest"))
                    }
                    history=data;pending=null;replacing=null
                    notice=if(action=="submit")"Queued. Refresh for progress." else "Updated private jobs."
                }
            } catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Action unconfirmed. Refresh before submitting another job."}
            finally{busy=false}
        }
    }
    Text("Private generation and processing",style=MaterialTheme.typography.titleMedium)
    Text("Video understanding combines sampled frames, a local audio transcript and optional SRT/VTT sidecar captions in one source-bound result. Results expire within 24 hours.")
    TextButton({send("list")},enabled=ready){Text("Refresh models and jobs")}
    OutlinedTextField(query,{query=it},enabled=ready,singleLine=true,label={Text("Find prompts, filenames or visual answers")})
    TextButton({send("list",terms=query.trim())},enabled=ready&&query.isNotBlank()&&query.length<=100){Text("Search retained results")}
    Text(notice)
    history?.let{ view->
        val models=view.getJSONArray("deployments")
        if(models.length()==0){if(view.getJSONArray("jobs").length()==0)Text("No matching results or available deployments.")}
        else {
            OutlinedTextField(prompt,{prompt=it},label={Text("Question, prompt or speech text")},singleLine=true,enabled=ready)
            OutlinedTextField(seed,{seed=it},label={Text("Seed")},enabled=ready)
        }
        repeat(models.length()){i->
            val r=models.getJSONObject(i)
            Text(listOf("family","model","revision","device","digest").joinToString(" · "){r.getString(it)})
            Text(r.getInt("memory_mib").toString()+" MiB")
            val accepted=view.getJSONObject("inputs").optJSONArray(r.getString("family"))
            val presets=view.getJSONObject("presets").optJSONArray(r.getString("family"))
            val sources=view.getJSONArray("sources")
            val choices=(0 until sources.length()).map{sources.getJSONObject(it)}.filter{item->
                accepted!=null && (0 until accepted.length()).any{accepted.getString(it)==item.getString("mime")}
            }
            if(accepted!=null){
                Text("Private files up to 4 MiB. Video understanding samples frames and transcribes supported audio locally.")
                choices.forEach{item->
                    val token=item.getString("token")
                    FilterChip(selected=source==token,onClick={source=token},enabled=ready,
                        label={Text(item.getString("title")+" · "+item.getString("mime")+" · "+item.getString("object"))})
                }
                if(r.getString("family")=="video-understanding"){
                    val captionChoices=(0 until sources.length()).map{sources.getJSONObject(it)}.filter{
                        it.getString("mime") in listOf("text/vtt","application/x-subrip")
                    }
                    Text("Optional subtitle or caption file")
                    FilterChip(selected=captionSource.isBlank(),onClick={captionSource=""},enabled=ready,
                        label={Text("No sidecar captions")})
                    captionChoices.forEach{item->
                        val token=item.getString("token")
                        FilterChip(selected=captionSource==token,onClick={captionSource=token},enabled=ready,
                            label={Text(item.getString("title")+" · "+item.getString("mime"))})
                    }
                }
            }
            val retained=view.getJSONArray("jobs")
            val candidates=(0 until retained.length()).map{retained.getJSONObject(it)}.filter{j->
                j.optJSONObject("execution")?.optString("replacement_state")=="review_required" &&
                    listOf("family","digest","revision","device").all{k->j.getJSONObject("route").optString(k)==r.optString(k)}
            }
            FilterChip(selected=replacing==null,onClick={replacing=null},enabled=ready,label={Text("New independent request")})
            candidates.forEach{job->
                val previous=job.getString("id")
                FilterChip(selected=replacing==previous,onClick={replacing=previous},enabled=ready,
                    label={Text("Fresh exact review of "+previous+" (seed "+job.getInt("seed")+")")})
            }
            if(replacing!=null)Text("Authorize a fresh job with the exact prior inputs, not a retry.")
            val allowed=ready&&pending==null&&(replacing==null||candidates.any{it.getString("id")==replacing})&&
                (accepted==null||choices.any{it.getString("token")==source})
            if(presets!=null){
                repeat(presets.length()){index->
                    val operation=presets.getString(index)
                    Button({send("submit",route=r,preset=operation)},enabled=allowed){Text("Apply "+operation)}
                }
            } else {
                Button({send("submit",route=r)},enabled=allowed&&prompt.isNotBlank()){
                    Text(if(accepted!=null)"Process private upload" else "Authorize generation with this model")
                }
            }
        }
        val erased=view.optJSONArray("erased_history")
        if(erased==null)Text("Erased execution history unavailable.")
        else if(erased.length()>0){
            Text("Recent erased execution history")
            repeat(erased.length()){i->
                val h=erased.getJSONObject(i)
                Text(h.getString("job_id")+" · History erased · "+h.getInt("confirmed_attempts")+" of "+
                    h.getInt("attempts")+" releases confirmed; "+h.getInt("primary_holds")+" primary and "+
                    h.getInt("delegated_holds")+" delegated holds retained.")
            }
        }
        val jobs=view.getJSONArray("jobs")
        repeat(jobs.length()){i->
            val j=jobs.getJSONObject(i)
            val id=j.getString("id")
            Text(j.getJSONObject("route").getString("model")+" · "+j.getString("state")+" · Seed "+j.getInt("seed"))
            Text("Attempt "+j.getInt("attempt")+" · Expires "+j.getString("expires_at"))
            Text(neuralExecutionLabel(j.optJSONObject("execution"),id))
            if(j.opt("longform")==true){
                key(workspace,j.getString("actor_id"),id){LongformMedia(api,workspace,j.getString("actor_id"),id,ready,export)}
            }
            if(j.opt("streaming_captions")==true){
                key(workspace,j.getString("actor_id"),id,"streaming"){StreamingCaptionMedia(api,workspace,j.getString("actor_id"),id,ready,export)}
            }
            if(j.opt("video_intervals")==true){
                key(workspace,j.getString("actor_id"),id,"video"){VideoIntervalMedia(api,workspace,j.getString("actor_id"),id,ready,export)}
            }
            if(!j.isNull("error"))Text(j.getString("error"))
            if(!j.isNull("receipt")){
                val receipt=j.getJSONObject("receipt")
                if(!receipt.isNull("operation"))Text(receipt.getString("operation"))
                Text("Output "+receipt.getString("sha256"))
                if(!receipt.isNull("source_sha256"))Text("Input "+receipt.getString("source_sha256"))
                if(!receipt.isNull("source_token"))Text("Source version "+receipt.getString("source_token"))
                if(!receipt.isNull("caption_sha256"))Text("Caption sidecar SHA-256 "+receipt.getString("caption_sha256"))
                if(!receipt.isNull("caption_source_token"))Text("Caption sidecar version "+receipt.getString("caption_source_token"))
                TextButton({send("read",id)},enabled=ready){Text("Load private result")}
                if(j.getString("state")=="succeeded" && j.getJSONObject("route").getString("family") in setOf("speech-caption-srt","speech-caption-vtt") &&
                    receipt.getString("mime") in setOf("application/x-subrip","text/vtt") &&
                    !receipt.isNull("source_token") && !receipt.isNull("source_sha256")){
                    key(workspace,j.getString("actor_id"),id){
                        CaptionRevisions(api,workspace,j.getString("actor_id"),id,receipt.getString("sha256"),
                            receipt.getString("source_token"),receipt.getString("source_sha256"),j.opt("streaming_captions")==true,ready,export)
                    }
                }
            }
            if(j.getString("state") in listOf("queued","running")){
                TextButton({send("cancel",id)},enabled=ready&&j.optJSONObject("execution")?.optBoolean("can_cancel",true)!=false){Text("Cancel generation")}
            } else if(erasing==id){
                TextButton({send("erase",id)},enabled=ready){Text("Confirm erasing prompt and result")}
            } else TextButton({erasing=id},enabled=ready){Text("Erase")}
        }
    }
    preview?.let{ p->
        Button({export(p.path.substringAfterLast('/'),p.bytes)},enabled=ready){Text("Export original")}
        if(p.path.substringAfterLast('.') in listOf("txt","vtt","srt"))Text(p.bytes.decodeToString())
        else key(p.path){MediaDraft(api,workspace,p.actor,p.path,ready,p.bytes,upload)}
        TextButton({preview=null}){Text("Close result")}
    }
}

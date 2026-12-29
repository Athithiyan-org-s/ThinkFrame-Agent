package com.thinkframe.mobile

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.json.JSONArray
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.UUID
import java.security.MessageDigest

private val formats=mapOf("png" to "image/png","jpg" to "image/jpeg","webp" to "image/webp","wav" to "audio/wav",
    "mp3" to "audio/mpeg","mp4" to "video/mp4","webm" to "video/webm",
    "aiff" to "audio/aiff","bmp" to "image/bmp","mov" to "video/quicktime","mkv" to "video/x-matroska",
    "flac" to "audio/flac","ogg" to "audio/ogg","m4a" to "audio/mp4","srt" to "application/x-subrip","vtt" to "text/vtt")
private val pathRegex=Regex("[a-f0-9-]{36}[.](png|jpg|webp|bmp|wav|mp3|aiff|mp4|webm|mov|mkv|flac|ogg|m4a|srt|vtt)")
internal fun mediaType(workspace:String,user:String,path:String):String{
    val prefix=workspace+"/"+user+"/"
    require(path.startsWith(prefix)&&pathRegex.matches(path.removePrefix(prefix)))
    return formats.getValue(path.substringAfterLast('.'))
}
internal fun readMedia(input:InputStream,limit:Int=33554432):ByteArray{
    val out=ByteArrayOutputStream()
    val chunk=ByteArray(65536)
    while(true){
        val size=input.read(chunk)
        if(size<0)break
        require(size>0&&out.size()+size<=limit)
        out.write(chunk,0,size)
    }
    require(out.size()>0)
    return out.toByteArray()
}
private data class ConfirmMedia(val text:String,val apply:()->Unit)

@Composable
fun PrivateMedia(api:NativeApi,workspace:String,back:()->Unit){
    val scope=rememberCoroutineScope()
    val resolver=LocalContext.current.contentResolver
    var actor by remember(workspace){mutableStateOf<String?>(null)}
    var files by remember(workspace){mutableStateOf(emptyList<JSONObject>())}
    var jobs by remember(workspace){mutableStateOf(emptyList<JSONObject>())}
    var title by remember{mutableStateOf("")}
    var notice by remember{mutableStateOf("")}
    var busy by remember{mutableStateOf(false)}
    var pending by remember(workspace){mutableStateOf<ConfirmMedia?>(null)}
    var editing by remember(workspace){mutableStateOf<String?>(null)}
    var selected by remember{mutableStateOf<String?>(null)}
    var renderJobs by remember(workspace){mutableStateOf(emptyList<JSONObject>())}
    var design by remember(workspace){mutableStateOf("""{"kind":"graphic","palette":[[20,25,40],[240,170,60]],"shapes":[{"kind":"oval","x":24,"y":24,"w":80,"h":80,"color":1}]}""")}
    var pendingRender by remember(workspace){mutableStateOf<String?>(null)}
    var renderExport by remember(workspace){mutableStateOf<ByteArray?>(null)}
    val exportRender=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")){uri->
        val data=renderExport;renderExport=null
        if(uri!=null&&data!=null){
            scope.launch{
                busy=true
                try{
                    withContext(Dispatchers.IO){checkNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(data)}}
                    notice="Exported artifact. Upload the copy to retain it in private media."
                }catch(e:CancellationException){throw e}
                catch(_:Exception){notice="Artifact export unconfirmed."}
                finally{busy=false}
            }
        }
    }

    fun render(action:String,id:String?=null,reviewed:String?=null){
        if(busy)return
        busy=true;notice=""
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user);actor=user
                val cmd=JSONObject().put("operation","media_render").put("action",action).put("consent",action=="submit"||action=="erase")
                var target=id
                if(action=="submit"){
                    require(pendingRender==null&&reviewed!=null&&reviewed.toByteArray().size<=8192)
                    val parsed=JSONObject(checkedJson(reviewed))
                    target=UUID.randomUUID().toString();pendingRender=target
                    cmd.put("design",parsed)
                }
                if(target!=null)cmd.put("id",target)
                val raw=JSONArray(api.templateCommand(workspace,user,"workflow",cmd))
                require(raw.length()<=20)
                val seen=mutableSetOf<String>()
                val list=List(raw.length()){i->
                    val row=raw.getJSONObject(i)
                    val key=row.getString("id");UUID.fromString(key)
                    require(seen.add(key)&&row.getString("workspace_id")==workspace&&row.getString("actor_id")==user)
                    require(row.getString("mime") in listOf("image/bmp","audio/wav")&&row.getString("state") in listOf("queued","running","succeeded","failed","cancelled","reconciliation_required"))
                    require(row.isNull("artifact")||(action=="read"&&row.getString("state")=="succeeded"))
                    require(java.time.Instant.parse(row.getString("expires_at")).isAfter(java.time.Instant.now()));row
                }
                if(action=="submit"||action=="read")require(list.size==1&&list.single().getString("id")==target)
                if(action=="erase")require(list.none{it.getString("id")==target})
                if(action=="read"){
                    val row=list.single()
                    val artifact=row.getJSONObject("artifact")
                    val hex=artifact.get("hex") as String;val size=artifact.get("bytes") as Int
                    require(size in 44..16502&&hex.length==size*2&&hex.matches(Regex("[a-f0-9]+"))&&artifact.getString("mime")==row.getString("mime"))
                    val bytes=hex.chunked(2).map{it.toInt(16).toByte()}.toByteArray()
                    val digest=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it.toInt() and 255)}
                    require(digest==artifact.getString("sha256"))
                    renderExport=bytes;exportRender.launch(target+(if(row.getString("mime")=="image/bmp")".bmp" else ".wav"))
                }else if(action=="submit"){
                    renderJobs=list+renderJobs.filter{it.getString("id")!=target}
                    pendingRender=null;notice="Render submitted. Refresh to see its result."
                }else{
                    renderJobs=list
                    if(action=="list"&&list.any{it.getString("id")==pendingRender})pendingRender=null
                    notice="Render history refreshed."
                }
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Render action unconfirmed. Refresh before retrying."}
            finally{busy=false}
        }
    }

    fun load(action:String="files",path:String?=null,id:String?=null,uri:Uri?=null,copy:Pair<String,ByteArray>?=null){
        if(busy)return
        busy=true;notice=""
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user)
                actor=user
                suspend fun records(body:JSONObject):List<JSONObject>{
                    val data=JSONArray(api.templateCommand(workspace,user,"workflow",body))
                    require(data.length()<=20)
                    return List(data.length()){i->
                        val row=data.getJSONObject(i)
                        require(row.getString("actor_id")==user&&row.getString("workspace_id")==workspace)
                        mediaType(workspace,user,row.getString("path"))
                        row
                    }
                }
                if(action in listOf("submit","list","cancel","erase")){
                    val cmd=JSONObject().put("operation","speech").put("action",action)
                        .put("consent",action=="submit"||action=="erase")
                    if(path!=null)cmd.put("path",path)
                    if(action!="list")cmd.put("id",id?:UUID.randomUUID().toString())
                    jobs=records(cmd).onEach{job->
                        UUID.fromString(job.getString("id"))
                        require(listOf(".wav",".aiff",".mp3",".flac",".ogg",".m4a",".mp4",".mov",".webm",".mkv").any{job.getString("path").endsWith(it)}&&(job.isNull("text")||job.getString("state")=="succeeded"))
                        job.getString("expires_at");job.getString("state")
                    }
                    notice=jobs.size.toString()+" speech jobs."
                    return@launch
                }
                suspend fun saveCopy(name:String,mime:String,bytes:ByteArray){
                    val slot=records(JSONObject().put("operation","media_reserve").put("title",name).put("mime",mime)).single()
                    val destination=slot.getString("path")
                    require(mediaType(workspace,user,destination)==mime)
                    api.mediaObject(workspace,user,destination,"upload",bytes)
                }
                if(action=="copy"&&copy!=null){
                    saveCopy(copy.first,if(copy.first.endsWith(".wav"))"audio/wav" else "image/png",copy.second)
                    editing=null
                }else if(action=="upload"){
                    require(uri!=null&&uri.scheme=="content")
                    val mime=when(val value=resolver.getType(uri)){
                        "audio/x-wav","audio/wave"->"audio/wav"
                         "audio/x-aiff"->"audio/aiff"
                         "image/x-ms-bmp"->"image/bmp"
                        else->checkNotNull(value)
                    }
                    require(mime in formats.values)
                    val bytes=withContext(Dispatchers.IO){checkNotNull(resolver.openInputStream(uri)).use{readMedia(it)}}
                    saveCopy(title,mime,bytes)
                    title=""
                }else if(action=="delete"){
                    api.mediaObject(workspace,user,checkNotNull(path),"delete")
                    jobs=emptyList()
                }else if(action=="download"){
                    require(uri!=null&&uri.scheme=="content")
                    val data=api.mediaObject(workspace,user,checkNotNull(path),"download")
                    withContext(Dispatchers.IO){checkNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(data)}}
                    notice="Saved to device."
                    return@launch
                }
                files=records(JSONObject().put("operation","media_list")).onEach{it.getString("title")}
                notice=files.size.toString()+" private files."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){jobs=emptyList();files=emptyList();notice="Action unconfirmed. Refresh files and jobs before retrying."}
            finally{busy=false}
        }
    }

    val picker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){uri->
        if(uri!=null)pending=ConfirmMedia("Upload the selected file as "+title+" to private workspace storage?"){load("upload",uri=uri)}
    }
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")){uri->
        val path=selected
        if(uri!=null&&path!=null)load("download",path,uri=uri)
        selected=null
    }
    pending?.let{request->
        AlertDialog(onDismissRequest={pending=null},title={Text("Confirm media action")},text={Text(request.text)},
            confirmButton={TextButton({pending=null;request.apply()},enabled=!busy){Text("Confirm")}},
            dismissButton={TextButton({pending=null}){Text("Cancel")}})
    }
    LaunchedEffect(workspace){load()}
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{NeuralMedia(api,workspace,!busy&&renderExport==null,export={name,data->renderExport=data;exportRender.launch(name)}){name,data->
            pending=ConfirmMedia("Save a separate private file?"){load("copy",copy=name to data)}
        }}
        item{
            TextButton(back,enabled=!busy){Text("Back")}
            Text("Private media",style=MaterialTheme.typography.titleLarge)
            Text("Up to 32 MiB. Exported files remain outside ThinkFrame.")
            OutlinedTextField(title,{if(it.length<=120)title=it},enabled=!busy,label={Text("Upload title")})
            OutlinedButton({picker.launch((formats.values+listOf("audio/x-wav","audio/x-aiff","image/x-ms-bmp")).toTypedArray())},enabled=!busy&&title.isNotBlank()){Text("Choose file")}
            actor?.let{owner->
                key(workspace,owner){
                    CameraDraft(!busy && pending==null){bytes->
                        pending=ConfirmMedia("Upload this camera thumbnail as a new private PNG in this workspace?"){
                            if(owner==actor)load("copy",copy="thinkframe-camera.png" to bytes)
                        }
                    }
                }
            }
            Button({load()},enabled=!busy){Text("Refresh files")}
            if(busy)LinearProgressIndicator()
            if(notice.isNotEmpty())Text(notice)
        }
        items(files,key={it.getString("path")}){ row->
            val path=row.getString("path")
            Text(row.getString("title")+" · "+path.substringAfterLast('.'))
            TextButton({selected=path;save.launch("thinkframe."+path.substringAfterLast('.'))},enabled=!busy){Text("Save to device")}
            if(path.substringAfterLast('.') in listOf("png","jpg","webp","bmp","wav","mp4","webm","mov")){
                TextButton({editing=if(editing==path)null else path},enabled=!busy){
                    Text(if(editing==path)"Close editor" else "Edit on device")
                }
                if(editing==path)actor?.let{user->
                    MediaDraft(api,workspace,user,path,!busy){name,bytes->
                        pending=ConfirmMedia("Upload "+name+" as a separate private file?"){load("copy",copy=name to bytes)}
                    }
                }
            }
            if(listOf(".wav",".aiff",".mp3",".flac",".ogg",".m4a",".mp4",".mov",".webm",".mkv").any{path.endsWith(it)})TextButton({pending=ConfirmMedia("Decode this private audio or video locally and retain its transcript for up to 24 hours?"){
                load("submit",path)
            }},enabled=!busy){Text("Transcribe locally")}
            TextButton({pending=ConfirmMedia("Delete "+row.getString("title")+" from storage?"){load("delete",path)}},enabled=!busy){Text("Delete file")}
        }
        item{
            Text("Private background renders",style=MaterialTheme.typography.titleMedium)
            Text("Local procedural BMP graphics and short WAV melodies. Retained for 24 hours.")
            TextButton({design="""{"kind":"graphic","palette":[[20,25,40],[240,170,60]],"shapes":[{"kind":"oval","x":24,"y":24,"w":80,"h":80,"color":1}]}"""},enabled=!busy){Text("Graphic preset")}
            TextButton({design="""{"kind":"melody","duration_ms":1000,"notes":[{"start_ms":0,"length_ms":450,"frequency_hz":440,"gain":600}]}"""},enabled=!busy){Text("Melody preset")}
            OutlinedTextField(design,{if(it.length<=8192)design=it},enabled=!busy,label={Text("Reviewed design JSON")},minLines=5)
            Button({val reviewed=design;pending=ConfirmMedia("Render this exact design locally and retain it privately for up to 24 hours?"){render("submit",reviewed=reviewed)}},enabled=!busy&&pendingRender==null){Text("Review and submit render")}
            Button({render("list")},enabled=!busy){Text("Refresh renders")}
            pendingRender?.let{key->
                Text("Unconfirmed submission: "+key)
                TextButton({pending=ConfirmMedia("Clear the reference without retrying? The original job may still exist."){pendingRender=null}},enabled=!busy){Text("Clear reference")}
            }
        }
        items(renderJobs,key={it.getString("id")}){row->
            val id=row.getString("id");val state=row.getString("state")
            Text(state+" · "+row.getString("mime"))
            Text(id+" · Expires "+row.getString("expires_at"))
            if(state=="succeeded")TextButton({render("read",id)},enabled=!busy&&renderExport==null){Text("Download verified artifact")}
            if(state in listOf("queued","running"))TextButton({render("cancel",id)},enabled=!busy){Text("Request cancellation")}
            else TextButton({pending=ConfirmMedia("Erase retained design and artifact? Exported copies are unaffected."){render("erase",id)}},enabled=!busy){Text("Erase design and artifact")}
        }
        item{
            Text("Supported private audio and video are decoded offline to mono 16 kHz PCM, with at most 20 seconds of audio and a 4 MiB source limit.")
            Button({load("list")},enabled=!busy){Text("Refresh speech jobs")}
        }
        items(jobs){ row->
            val state=row.getString("state")
            val id=row.getString("id")
            val path=row.getString("path")
            Text(state+" · "+(files.firstOrNull{it.getString("path")==path}?.getString("title")?:path))
            Text("Expires "+row.getString("expires_at"))
            if(!row.isNull("text"))SelectionContainer{Text(row.getString("text"))}
            else if(state=="succeeded")Text("Source unavailable. Transcript hidden.")
            if(state in listOf("queued","running"))TextButton({load("cancel",id=id)},enabled=!busy){Text("Request cancellation")}
            else TextButton({pending=ConfirmMedia("Erase the transcript? The source remains."){load("erase",id=id)}},enabled=!busy){Text("Erase transcript")}
        }
    }
}

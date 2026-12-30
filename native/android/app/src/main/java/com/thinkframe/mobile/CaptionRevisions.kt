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
import org.json.JSONArray
import org.json.JSONObject

@Composable
internal fun CaptionRevisions(api:NativeApi,workspace:String,actor:String,job:String,
    generatedDigest:String,sourceToken:String,sourceDigest:String,streaming:Boolean,enabled:Boolean,export:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,job,generatedDigest,sourceToken,sourceDigest,streaming){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var history by remember(owner){mutableStateOf<JSONObject?>(null)}
    var texts by remember(owner){mutableStateOf<List<String>>(emptyList())}
    var language by remember(owner){mutableStateOf("")}
    var format by remember(owner){mutableStateOf("srt")}
    var saveConsent by remember(owner){mutableStateOf(false)}
    var eraseConsent by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var regenerationBusy by remember(owner){mutableStateOf(false)}
    var uncertain by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var prepared by remember(owner){mutableStateOf<Pair<String,ByteArray>?>(null)}
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    var cuePage by remember(owner){mutableStateOf(0)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel();prepared=null}}
    val ready=enabled && !busy && !regenerationBusy
    fun send(action:String,revision:Int?=null,exportFormat:String?=null){
        if(!ready)return
        val mutation=action in setOf("append","erase")
        val reviewed=history;val selected=reviewed?.optJSONObject("selected")
        val edits=texts.toList();val userLanguage=language.trim();val selectedFormat=format
        if(action=="append" && (reviewed==null || selected==null || reviewed.getInt("version")>=63 || uncertain || !saveConsent ||
            !selected.getBoolean("available") || selected.getInt("revision")!=reviewed.getInt("head_revision") || selected.getString("sha256")!=reviewed.getString("head_sha256") ||
            edits.size!=selected.getJSONArray("cues").length() || edits.any{!captionTextValid(it)} ||
            edits.sumOf{it.encodeToByteArray().size.toLong()}>reviewed.getJSONObject("limits").getInt("max_bytes")))return
        if(action=="erase" && (reviewed==null || reviewed.getInt("head_revision")==0 || reviewed.getInt("version")>=64 || uncertain || !eraseConsent))return
        busy=true;prepared=null;saveConsent=false;eraseConsent=false;notice="Contacting private caption history…"
        activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","caption_revisions").put("action",action).put("job_id",job).put("consent",mutation)
                if(mutation){
                    body.put("expected_version",checkNotNull(reviewed).getInt("version")).put("expected_sha256",reviewed.getString("head_sha256"))
                }
                if(action=="append"){
                    val ordered=JSONArray();edits.forEachIndexed{index,text->ordered.put(JSONObject().put("ordinal",index+1).put("text",text))}
                    body.put("edits",ordered).put("format",selectedFormat).put("language",userLanguage.takeIf{it.isNotEmpty()}?:JSONObject.NULL)
                        .put("expected_timing_revision",checkNotNull(selected).getInt("timing_revision"))
                }
                if(revision!=null)body.put("revision",revision)
                if(exportFormat!=null)body.put("format",exportFormat)
                val result=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                requireCaptionHistory(result,workspace,actor,job,generatedDigest,sourceToken,sourceDigest,streaming)
                val limits=requireCaptionLimits(result.getJSONObject("limits"),streaming)
                if(reviewed!=null)require(limits==requireCaptionLimits(reviewed.getJSONObject("limits"),streaming))
                val updated=result.optJSONObject("selected")
                if(revision!=null){
                    val expected=captionRows(checkNotNull(reviewed).getJSONArray("history")).first{it.getInt("revision")==revision}
                    require(updated!=null && updated.getInt("revision")==revision && updated.getString("sha256")==expected.getString("sha256"))
                }
                if(action=="append"){
                    val old=captionRows(checkNotNull(selected).getJSONArray("cues"))
                    val cues=captionRows(checkNotNull(updated).getJSONArray("cues"))
                    require(result.getInt("version")==checkNotNull(reviewed).getInt("version")+1 &&
                        result.getInt("head_revision")==result.getInt("version") && updated.getInt("revision")==result.getInt("head_revision") &&
                        updated.getString("origin")=="user_edited" && updated.getString("sha256")==result.getString("head_sha256") &&
                        updated.getInt("timing_revision")==selected.getInt("timing_revision") && captionSameGeneration(updated.optJSONObject("generation"),selected.optJSONObject("generation")) &&
                        captionLanguage(updated)==userLanguage.takeIf{it.isNotEmpty()} && cues.size==old.size && cues.withIndex().all{(index,cue)->
                            cue.getInt("ordinal")==old[index].getInt("ordinal") && cue.getLong("start_ms")==old[index].getLong("start_ms") &&
                                cue.getLong("end_ms")==old[index].getLong("end_ms") && cue.getString("text")==edits[index]})
                }else if(action=="erase"){
                    require(result.getInt("version")==checkNotNull(reviewed).getInt("version")+1 && result.getInt("head_revision")==0 &&
                        result.getString("head_sha256")==generatedDigest && result.getJSONArray("history").length()==1 &&
                        (updated==null || updated.getInt("revision")==0))
                }else if(action=="read" && revision==null)require(updated!=null && updated.getInt("revision")==result.getInt("head_revision"))
                if(action=="history")require(updated==null && result.isNull("export"))
                if(exportFormat!=null){
                    val artifact=result.getJSONObject("export")
                    require(artifact.getString("format")==exportFormat && artifact.getString("mime")==
                        if(exportFormat=="srt")"application/x-subrip" else "text/vtt")
                    val bytes=captionArtifactBytes(artifact,job,checkNotNull(updated).getInt("revision"),limits)
                    prepared=artifact.getString("filename") to bytes
                }
                history=result;uncertain=false;cuePage=0
                texts=updated?.getJSONArray("cues")?.let{captionRows(it).map{cue->cue.getString("text")}}?:emptyList()
                language=if(updated?.optString("origin")=="user_edited")captionLanguage(updated)?:"" else ""
                format=if(updated?.optString("mime")=="text/vtt")"vtt" else "srt"
                notice=when{action=="append"->"Immutable user-edited revision saved. History refreshed from the server."
                    action=="erase"->"All added generated tracks and text edits erased. The original retains its source-access and retention controls."
                    exportFormat!=null->"Authenticated export digest verified."
                    action=="history"->"Revision metadata loaded. Reading caption text still requires current source access."
                    else->"Authoritative caption history loaded."}
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){
                if(mutation)uncertain=true
                notice=if(mutation)"Caption operation unconfirmed or history changed. Reload current metadata before another change. No retry was sent."
                    else "Caption read unavailable. Load revision metadata to review or erase retained added tracks. No content was changed."
            }}
            finally{if(currentOwner===owner)busy=false}
        }
    }
    Column(verticalArrangement=Arrangement.spacedBy(8.dp)){
        Text("Caption text revisions and private export",style=MaterialTheme.typography.titleMedium)
        Text("Text edits preserve their selected generated timing track and remain labelled user-edited. Independently generated tracks require the separate receipt review below; neither operation verifies subtitle alignment.")
        TextButton({send("read")},enabled=ready){Text("Load current caption head")}
        TextButton({send("history")},enabled=ready){Text("Load revision metadata only")}
        Text(notice)
        history?.let{view->
            val limits=requireCaptionLimits(view.getJSONObject("limits"),streaming)
            Text("History version "+view.getInt("version")+" · Current revision "+view.getInt("head_revision")+" · Expires "+view.getString("expires_at"))
            Text("Caption profile v${limits.version}: at most ${limits.maxCues} cues, ${limits.maxBytes} artifact bytes and ${limits.durationMs} ms on the source clock.")
            SelectionContainer{Text("Source version: "+view.getString("source_token")+"\nSource SHA-256: "+view.getString("source_sha256")+
                "\nGenerated SHA-256: "+view.getString("generated_sha256")+"\nHead SHA-256: "+view.getString("head_sha256"))}
            captionRows(view.getJSONArray("history")).forEach{item->
                Text("Revision "+item.getInt("revision")+" · "+captionOrigin(item)+" · Timing revision "+item.getInt("timing_revision")+
                    " · "+item.getString("created_at")+" · "+(captionLanguage(item)?:"Language unspecified")+" · "+item.getString("language_origin").replace('_',' '))
                if(!item.getBoolean("available"))Text("Track content erased or no longer retained · "+item.getString("erased_at")+". Only provenance metadata remains.")
                item.optJSONObject("generation")?.let{generation->SelectionContainer{Text("Independent generation receipt and source\n"+generation.toString(2))}}
                TextButton({send("read",item.getInt("revision"))},enabled=ready&&item.getBoolean("available")){Text("Read revision "+item.getInt("revision"))}
            }
            view.optJSONObject("selected")?.let{selected->
                val editable=selected.getBoolean("available") && selected.getInt("revision")==view.getInt("head_revision") && selected.getString("sha256")==view.getString("head_sha256") && view.getInt("version")<63 && !uncertain
                Text("Selected revision "+selected.getInt("revision")+" · "+captionOrigin(selected)+" · Timing revision "+selected.getInt("timing_revision"))
                if(!editable)Text("This revision is read-only. Load the current head to prepare an edit when the retained history permits it.")
                val cues=captionRows(selected.getJSONArray("cues"))
                Text("Cues ${cuePage*32+1}–${minOf((cuePage+1)*32,cues.size)} of ${cues.size}. Saving includes every cue's text and preserves the entire timing track.")
                Row {
                    TextButton({cuePage-=1},enabled=ready&&cuePage>0){Text("Previous cues")}
                    TextButton({cuePage+=1},enabled=ready&&(cuePage+1)*32<cues.size){Text("Next cues")}
                }
                cues.drop(cuePage*32).take(32).forEach{cue->
                    val index=cue.getInt("ordinal")-1
                    Text("Cue "+cue.getInt("ordinal")+" · "+cue.getLong("start_ms")+"–"+cue.getLong("end_ms")+" ms (fixed)")
                    OutlinedTextField(texts.getOrElse(index){cue.getString("text")},{value->texts=texts.mapIndexed{offset,text->if(offset==index)value else text};saveConsent=false},
                        enabled=ready&&editable,singleLine=true,label={Text("Caption text for cue "+cue.getInt("ordinal"))})
                }
                Text("Each cue permits one printable line, up to 384 UTF-8 bytes, without caption markup.")
                OutlinedTextField(language,{language=it;saveConsent=false},enabled=ready&&editable,singleLine=true,label={Text("Language supplied by you (optional, e.g. en or ta-IN)")})
                Row{listOf("srt","vtt").forEach{item->FilterChip(selected=format==item,onClick={format=item;saveConsent=false},enabled=ready&&editable,label={Text(item.uppercase())})}}
                Row{Checkbox(saveConsent,{saveConsent=it},enabled=ready&&editable);Text("Save this exact text and language as a new immutable revision with the displayed timestamps.")}
                Button({send("append")},enabled=ready&&editable&&saveConsent&&texts.all{captionTextValid(it)}&&texts.sumOf{it.encodeToByteArray().size.toLong()}<=limits.maxBytes&&
                    (language.isBlank()||language.trim().matches(Regex("^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$")))){Text("Save user-edited revision")}
                TextButton({send("read",selected.getInt("revision"),"srt")},enabled=ready){Text("Prepare private SRT export")}
                TextButton({send("read",selected.getInt("revision"),"vtt")},enabled=ready){Text("Prepare private WebVTT export")}
            }
            if(view.getInt("head_revision")>0){
                Text("Erasing added history removes adopted generated tracks and user-edited text, including unavailable tracks. The original and independently executed media jobs have separate deletion controls. Bounded adoption receipt metadata remains.")
                Row{Checkbox(eraseConsent,{eraseConsent=it},enabled=ready&&!uncertain);Text("Permanently erase all displayed added tracks and text edits.")}
                TextButton({send("erase")},enabled=ready&&!uncertain&&eraseConsent){Text("Erase added caption history")}
            }
            if(view.getInt("version")>=63)Text("The shared edit and adoption limit has been reached. Remaining added history can still be erased.")
        }
        prepared?.let{(name,bytes)->Button({export(name,bytes)},enabled=ready){Text("Export verified "+name)}}
        CaptionRegeneration(api,workspace,actor,job,generatedDigest,sourceToken,sourceDigest,streaming,enabled&&!busy,
            onBusy={value->regenerationBusy=value;if(value){prepared=null;saveConsent=false;eraseConsent=false}},adopted={value->
                history=value;uncertain=false;prepared=null;saveConsent=false;eraseConsent=false;cuePage=0
                val selected=value.optJSONObject("selected")
                texts=selected?.getJSONArray("cues")?.let{captionRows(it).map{cue->cue.getString("text")}}?:emptyList()
                language=if(selected?.optString("origin")=="user_edited")captionLanguage(selected)?:"" else ""
                format=if(selected?.optString("mime")=="text/vtt")"vtt" else "srt"
                notice="Caption adoption receipt confirmed. Showing the current server head and retained immutable history."
            },uncertain={uncertain=true;saveConsent=false;eraseConsent=false},export=export)
    }
}

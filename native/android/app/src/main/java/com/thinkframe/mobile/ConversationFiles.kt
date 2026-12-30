package com.thinkframe.mobile

import android.util.JsonReader
import android.util.JsonToken
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

data class CopyItem(val id:String,val created:String,val size:Int)
data class CopyIndex(val actor:String,val enabled:Boolean,val entries:List<CopyItem>,val encrypted:ByteArray?=null)

private const val limit=4*1024*1024
private val header="ThinkFrame private conversation v1\n".encodeToByteArray()
private data class FileTurn(val prompt:String,val answer:String?,val model:String)
private data class OpenedConversation(val actor:String,val workspace:String,val title:String?,val turns:List<FileTurn>)

private fun cipher(mode:Int,password:String,salt:ByteArray,nonce:ByteArray):Cipher {
    require(password.trim().length>=16 && password.length<=256)
    val chars=password.toCharArray()
    val spec=PBEKeySpec(chars,salt,600000,256)
    chars.fill('\u0000')
    val raw=try{SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded}
            finally{spec.clearPassword()}
    return try {
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode,SecretKeySpec(raw,"AES"),GCMParameterSpec(128,nonce))
            updateAAD(header)
        }
    } finally { raw.fill(0) }
}

private fun JsonReader.fields(names:Set<String>,field:(String)->Unit){
    val remaining=names.toMutableSet()
    beginObject()
    while(hasNext()){
        val key=nextName()
        require(remaining.remove(key))
        field(key)
    }
    endObject()
    require(remaining.isEmpty())
}

private fun JsonReader.text(max:Int,nullable:Boolean=false):String? {
    if(nullable && peek()==JsonToken.NULL){nextNull();return null}
    require(peek()==JsonToken.STRING)
    return nextString().also{require(it.length<=max)}
}

private fun openFile(input:ByteArray,password:String,actor:String,workspace:String):OpenedConversation {
    val pos=header.size
    require(input.size in (pos+45)..limit && input.copyOfRange(0,pos).contentEquals(header))
    val crypto=cipher(Cipher.DECRYPT_MODE,password,input.copyOfRange(pos,pos+16),input.copyOfRange(pos+16,pos+28))
    val bytes=crypto.doFinal(input,pos+28,input.size-pos-28)
    val turns=mutableListOf<FileTurn>()
    var title:String?=null
    try {
        JsonReader(bytes.decodeToString(throwOnInvalidSequence=true).reader()).use { reader ->
            reader.fields(setOf("workspace","actor","title","turns")){ key ->
                when(key){
                    "actor"->require(reader.text(36)==actor)
                    "workspace"->require(reader.text(36)==workspace)
                    "title"->title=reader.text(100,true)
                    "turns"->{
                        reader.beginArray()
                        while(reader.hasNext()){
                            require(turns.size<100)
                            var prompt=""
                            var model=""
                            var answer:String?=null
                            reader.fields(setOf("model","id","prompt","answer")){ field ->
                                when(field){
                                    "id"->{val id=reader.text(36)!!;require(UUID.fromString(id).toString()==id.lowercase())}
                                    "model"->model=reader.text(200)!!
                                    "prompt"->prompt=reader.text(4000)!!
                                    "answer"->answer=reader.text(12000,true)
                                }
                            }
                            turns.add(FileTurn(prompt,answer,model))
                        }
                        reader.endArray()
                    }
                }
            }
            require(reader.peek()==JsonToken.END_DOCUMENT && turns.isNotEmpty())
        }
        return OpenedConversation(actor,workspace,title,turns)
    }finally{bytes.fill(0)}
}

private suspend fun exportFile(api:NativeApi,workspace:String,row:IndexEntry,password:String):ByteArray {
    val actor=api.approvalIdentity()
    require(row.actor==actor && row.count in 1..100 && row.title.length<=100)
    val turns=mutableListOf<GeminiRun>()
    for(offset in 0 until row.count step 10){
        turns.addAll(api.geminiRuns(workspace,row.id,offset))
    }
    require(turns.size==row.count && turns.map{it.id}.toSet().size==row.count && turns.any{it.id==row.id})
    require(api.searchIndex(workspace,row.id,row.archived).any{
        it.id==row.id && it.actor==actor && it.stamp==row.stamp && it.revision==row.revision
    })
    val records=JSONArray()
    for(turn in turns.asReversed()){
        require(turn.actor==actor && turn.state !in setOf("queued","running") && turn.answerState!="accounting_pending")
        require(turn.prompt.length<=4000 && turn.model.length<=200 && (turn.answer?.length?:0)<=12000)
        records.put(JSONObject().put("id",turn.id).put("model",turn.model).put("prompt",turn.prompt)
            .put("answer",turn.answer?:JSONObject.NULL))
    }
    val bytes=JSONObject().put("actor",actor).put("workspace",workspace).put("title",row.title)
        .put("turns",records).toString().encodeToByteArray()
    try{
        require(bytes.size+header.size+44<=limit)
        val random=SecureRandom()
        val salt=ByteArray(16).also{random.nextBytes(it)}
        val nonce=ByteArray(12).also{random.nextBytes(it)}
        return header+salt+nonce+cipher(Cipher.ENCRYPT_MODE,password,salt,nonce).doFinal(bytes)
    }finally{bytes.fill(0)}
}

@Composable
fun ConversationFiles(api:NativeApi,workspace:String,entries:List<IndexEntry>,enabled:Boolean,append:(String)->Boolean){
    val scope=rememberCoroutineScope()
    val resolver=LocalContext.current.contentResolver
    var password by remember{mutableStateOf("")}
    var repeat by remember{mutableStateOf("")}
    var copies by remember{mutableStateOf<CopyIndex?>(null)}
    var deleting by remember{mutableStateOf<CopyItem?>(null)}
    var selected by remember{mutableStateOf<IndexEntry?>(null)}
    var result by remember{mutableStateOf<OpenedConversation?>(null)}
    var encrypted by remember{mutableStateOf<Pair<String,ByteArray>?>(null)}
    var excerpt by remember{mutableStateOf("")}
    var index by remember{mutableIntStateOf(0)}
    var busy by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    var show by remember{mutableStateOf(false)}
    val latestAppend by rememberUpdatedState(append)
    val ready=enabled&&!busy&&encrypted==null
    fun run(action:suspend ()->Unit){
        if(busy)return
        busy=true
        notice="Processing…"
        scope.launch {
            try{withTimeout(60000){action()}}
            catch(e:TimeoutCancellationException){notice="Operation timed out."}
            catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Check passphrase, account, size and settled history. Refresh copies before retrying."}
            finally{password="";repeat="";busy=false}
        }
    }
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")){uri->
        val payload=encrypted
        encrypted=null
        if(uri==null || payload==null)notice="File not saved."
        else run{
            require(api.approvalIdentity()==payload.first)
            withContext(Dispatchers.IO){
                requireNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(payload.second)}
            }
            notice="Encrypted file saved."
        }
    }
    val open=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){uri->
        if(uri==null){password="";repeat=""}
        else run {
            val actor=api.approvalIdentity()
            val secret=password
            val text=withContext(Dispatchers.IO){
                val input=requireNotNull(resolver.openInputStream(uri)).use{readMedia(it,limit)}
                openFile(input,secret,actor,workspace)
            }
            require(api.approvalIdentity()==actor)
            result=text;index=0;notice="Imported text is unverified. Review excerpts before sending."
        }
    }
    OutlinedButton({show=!show;copies=null;result=null;excerpt="";password="";repeat="";notice=""},enabled=ready){
        Text(if(show)"Close encrypted files" else "Encrypted conversation files")
    }
    if(!show)return
    Text("Use a unique passphrase of 16–256 characters. Keep it separately. ThinkFrame cannot recover it.")
    Button({run{
        copies=null
        val actor=api.approvalIdentity()
        copies=api.chatCopies(workspace,actor,"list")
        notice=""
    }},enabled=ready){Text("Refresh private workspace copies")}
    copies?.let{list->
        Text("${list.entries.size}/20 encrypted copies · 1 MiB each. "+if(list.enabled)"Keep your passphrase separately." else "New saves disabled.")
        list.entries.forEach{item->
            Text("${item.created} · ${item.size} bytes")
            TextButton({run{
                result=null;excerpt=""
                val secret=password
                val receipt=api.chatCopies(workspace,list.actor,"read",item.id)
                val decoded=withContext(Dispatchers.Default){
                    openFile(requireNotNull(receipt.encrypted),secret,list.actor,workspace)
                }
                require(api.approvalIdentity()==list.actor)
                copies=receipt.copy(encrypted=null)
                result=decoded;index=0;notice="Unverified text. Review before sending."
            }},enabled=ready && password.trim().length>=16){Text("Open with passphrase")}
            TextButton({deleting=item},enabled=ready){Text("Delete workspace copy")}
        }
        deleting?.let{item->
            AlertDialog(onDismissRequest={deleting=null},title={Text("Permanently delete this encrypted copy?")},
                text={Text(item.created+" · Device files will remain.")},
                confirmButton={TextButton({deleting=null;run{
                    copies=api.chatCopies(workspace,list.actor,"delete",item.id)
                    notice="Workspace copy deleted."
                }},enabled=ready){Text("Delete")}},
                dismissButton={TextButton({deleting=null}){Text("Cancel")}})
        }
    }
    OutlinedTextField(password,{if(it.length<=256)password=it},label={Text("Passphrase")},enabled=ready,
        visualTransformation=PasswordVisualTransformation(),singleLine=true)
    Button({result=null;excerpt="";open.launch(arrayOf("*/*"))},enabled=ready&&password.trim().length>=16){
        Text("Open .tfc on this device")
    }
    OutlinedTextField(repeat,{if(it.length<=256)repeat=it},label={Text("Repeat for export")},enabled=ready,
        visualTransformation=PasswordVisualTransformation(),singleLine=true)
    if(password.trim().length>=16 && password==repeat)entries.forEach{row->
        TextButton({selected=row},enabled=ready&&row.count in 1..100){Text("Export "+row.title.ifEmpty{row.preview})}
    }
    selected?.let{row->
        AlertDialog(onDismissRequest={selected=null},title={Text("Encrypt and save?")},
            text={Text("Export "+row.count+" retained prompts and released answers. This copy survives deletion and expiry.")},
            confirmButton={TextButton({
                selected=null
                run {
                    val secret=password
                    val bytes=withContext(Dispatchers.IO){exportFile(api,workspace,row,secret)}
                    require(api.approvalIdentity()==row.actor)
                    encrypted=row.actor to bytes
                    try{save.launch("thinkframe-conversation.tfc");notice=""}
                    catch(e:Exception){encrypted=null;throw e}
                }
            },enabled=ready){Text("Save to device")}},
            dismissButton={
                val list=copies
                if(list!=null && list.actor==row.actor && list.enabled && list.entries.size<20){
                    TextButton({selected=null;run{
                        val secret=password
                        val bytes=withContext(Dispatchers.IO){exportFile(api,workspace,row,secret)}
                        require(bytes.size<=1048576 && api.approvalIdentity()==list.actor)
                        copies=api.chatCopies(workspace,list.actor,"save",UUID.randomUUID().toString(),bytes)
                        notice="Encrypted workspace copy saved."
                    }},enabled=ready){Text("Save encrypted to workspace")}
                }
                TextButton({selected=null}){Text("Cancel")}
            })
    }
    Text(notice)
    result?.let{data->
        val turn=data.turns[index]
        Text(data.title?:"Imported conversation")
        Text((index+1).toString()+" of "+data.turns.size+" · "+turn.model)
        TextButton({index--;excerpt=""},enabled=ready&&index>0){Text("Previous")}
        TextButton({index++;excerpt=""},enabled=ready&&index<data.turns.lastIndex){Text("Next")}
        Text(turn.prompt)
        TextButton({excerpt=turn.prompt},enabled=ready){Text("Select prompt")}
        turn.answer?.let{answer->
            Text(answer)
            TextButton({excerpt=answer},enabled=ready){Text("Select answer")}
        }
        OutlinedTextField(excerpt,{if(it.length<=12000)excerpt=it},label={Text("Reference excerpt")},enabled=ready)
        Button({run{
            require(data.workspace==workspace && api.approvalIdentity()==data.actor && latestAppend(excerpt))
            excerpt="";notice="Review your draft before sending."
        }},enabled=ready&&excerpt.isNotBlank()){Text("Append reference to draft")}
    }
}

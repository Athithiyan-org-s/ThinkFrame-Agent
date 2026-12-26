package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.util.UUID
import org.json.JSONObject

@Composable
fun PrivateContext(api:NativeApi,workspace:String,enabled:Boolean,submitted:(String,Boolean)->Unit) {
    val scope=rememberCoroutineScope()
    var expanded by remember(workspace){mutableStateOf(false)}
    var objective by remember(workspace){mutableStateOf(true)}
    var prompt by remember(workspace){mutableStateOf("")}
    var collection by remember(workspace){mutableStateOf("")}
    var method by remember(workspace){mutableStateOf("text")}
    var query by remember(workspace){mutableStateOf("")}
    var memories by remember(workspace){mutableStateOf(false)}
    var preview by remember(workspace){mutableStateOf<JSONObject?>(null)}
    var notice by remember(workspace){mutableStateOf("")}
    var busy by remember(workspace){mutableStateOf(false)}
    var uncertain by remember(workspace){mutableStateOf(false)}
    val ready=enabled&&!busy

    fun perform(lookup:Boolean=false){
        if(!ready)return
        val reviewed=preview
        busy=true;notice=""
        scope.launch {
            try {
                val id=reviewed?.getString("id")?:UUID.randomUUID().toString()
                val body=JSONObject().put("id",id)
                if(lookup)body.put("operation","read")
                else {
                    body.put("mode",if(objective)"objective" else "chat").put("prompt",prompt)
                        .put("max_output",256).put("use_memories",memories)
                    if(query.isNotBlank()){
                        body.put("document_query",query).put("method",method)
                        if(collection.isNotBlank())body.put("collection",collection.trim())
                    }
                    if(reviewed==null)body.put("operation","context_preview")
                    else body.put("operation","context_submit").put("consent",true).put("digest",reviewed.getString("digest"))
                }
                val result=api.privateContext(workspace,body,reviewed)
                if(reviewed==null)preview=result
                else {
                    preview=null;uncertain=false;prompt="";query="";collection="";method="text";memories=false
                    submitted(id,objective)
                }
            }catch(e:CancellationException){throw e}
            catch(_:Exception){
                uncertain=reviewed!=null
                notice=if(uncertain)"Submission unconfirmed. Look up this ID before creating another request."
                    else "Private context unavailable. Check access, matching sources and size."
            }finally{busy=false}
        }
    }

    OutlinedButton({expanded=!expanded},enabled=ready){Text(if(expanded)"Hide context editor" else "New chat with private context")}
    if(!expanded)return
    val row=preview
    if(row==null){
        val limit=if(objective)400 else 2000
        Row{Checkbox(objective,{objective=it},enabled=ready);Text("Adaptive objective")}
        OutlinedTextField(prompt,{prompt=it},enabled=ready,label={Text("Message · up to "+limit+" bytes")},maxLines=8)
        OutlinedTextField(query,{if(it.length<=256)query=it},enabled=ready,label={Text("Private document search")})
        if(query.isNotBlank()){
            OutlinedTextField(collection,{if(it.length<=80)collection=it},enabled=ready,label={Text("Optional collection name")})
            for((value,label) in listOf("text" to "Full text","vector" to "Local vector","hybrid" to "Full text and local vector")){
                Row{RadioButton(method==value,{method=value},enabled=ready);Text(label)}
            }
            Text("A collection, vector or hybrid search requires a matching private excerpt.")
        }
        Row{Checkbox(memories,{memories=it},enabled=ready);Text("Include private memories if they fit")}
        Button({perform()},enabled=ready && prompt.isNotBlank() && prompt.toByteArray().size<=limit && (memories||query.isNotBlank())){
            Text("Preview without sending to Gemini")
        }
    }else{
        Text(row.getString("model_id")+" · up to "+row.getInt("max_output")+" output tokens")
        val docs=row.getJSONArray("documents");val mems=row.getJSONArray("memory_ids")
        Text("Retrieval: $method · ${docs.length()} excerpts · ${mems.length()} memories")
        repeat(docs.length()){i->val d=docs.getJSONObject(i)
            Text("Document ${d.getString("document_id")} · rev ${d.getString("revision").take(12)}… · chunk ${d.getInt("ordinal")}")
        }
        repeat(mems.length()){i->Text("Memory ${mems.getString(i)}")}
        SelectionContainer{Text(row.getString("prompt"))}
        Text("This exact prompt goes to Google Gemini. Copies remain in retained requests even if you delete a source. Objective follow-ups require separate authorization.")
        if(uncertain){
            SelectionContainer{Text(row.getString("id"))}
            OutlinedButton({perform(true)},enabled=ready){Text("Look up this request")}
        }
        Button({perform()},enabled=ready){Text(if(uncertain)"Retry only this ID and prompt" else "Authorize sending this prompt")}
        TextButton({preview=null;notice="";uncertain=false},enabled=ready){Text(if(uncertain)"Dismiss without retrying" else "Discard preview")}
    }
    if(busy)LinearProgressIndicator()
    if(notice.isNotEmpty())Text(notice)
}

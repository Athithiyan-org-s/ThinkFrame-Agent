package com.thinkframe.mobile

import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

data class EvidencePreview(val id:String,val prompt:String,val digest:String)

@Composable
fun LocalSynthesis(api:NativeApi,workspace:String,rows:List<GeminiRun>,enabled:Boolean,
                   retained:RetainedObjective?=null,retainedIDs:List<String> = emptyList()) {
    val scope=rememberCoroutineScope()
    var goal by remember{mutableStateOf("Compare these answers and explain differences. Cite the source IDs.")}
    var preview by remember{mutableStateOf<EvidencePreview?>(null)}
    var busy by remember{mutableStateOf(false)}
    var saved by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    Text("Synthesize on the workspace server’s local model. Approved excerpts remain in local history if the original is removed.")
    if(rows.size>1)OutlinedButton({
        goal="Advisory review only. For each excerpt, cite its ID and assess accuracy, completeness, clarity, relevance and instruction following. Explain evidence and limitations. Mark unknowns, especially when the original question or necessary facts are missing. Do not infer a winner from incomplete evidence."
        preview=null;notice="";saved=false
    },enabled=enabled&&!busy){Text("Use advisory review criteria")}
    OutlinedTextField(goal,{goal=it;preview=null;notice="";saved=false},label={Text("Local objective")},enabled=enabled&&!busy)
    preview?.let {SelectionContainer{Text(it.prompt)}}
    Button({
        val current=preview
        val id=current?.id?:UUID.randomUUID().toString()
        busy=true;notice=""
        scope.launch{
            try{
                val value=if(retained==null)api.transferEvidence(workspace,rows,goal,id,current)
                    else api.transferRetainedEvidence(workspace,retained,retainedIDs,goal,id,current)
                if(current==null)preview=value
                else {saved=true;notice="Saved in local team runs · "+id}
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Unavailable or unconfirmed. Check local history before retrying the same request."}
            finally{busy=false}
        }
    },enabled=enabled&&!busy&&!saved&&goal.isNotBlank()&&goal.toByteArray().size<=400){
        Text(if(preview==null)"Preview exact excerpts" else "Authorize this copy and queue local analysis")
    }
    if(notice.isNotEmpty())Text(notice)
}

@Composable
fun RetainedSynthesis(api:NativeApi,group:RetainedObjective,enabled:Boolean){
    var selected by remember(group.root,group.entries){mutableStateOf(emptyList<String>())}
    Text("Start a new local objective with up to three verified retained answers. No expired prompt is restored or hosted request replayed.")
    group.entries.filter{it.answerState=="available"&&it.receipt!=null}.forEach{entry->
        FilterChip(selected.contains(entry.id),{
            selected=if(entry.id in selected)selected-entry.id else if(selected.size<3)selected+entry.id else selected
        },{Text(entry.node+" · "+entry.id)},enabled=enabled&&(selected.size<3||entry.id in selected))
    }
    if(selected.isNotEmpty())key(group.root,selected){
        LocalSynthesis(api,group.workspace,emptyList(),enabled,group,selected)
    }
}

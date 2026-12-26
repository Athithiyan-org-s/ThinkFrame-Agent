package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.util.UUID

data class ShareApproval(val id:String,val requester:String,val document:String,val title:String,
    val revision:String,val digest:String,val state:String,val reviewer:String?,val expires:String)

@Composable
fun ApprovalPanel(api:NativeApi,workspace:Workspace,onBack:()->Unit) {
    val scope=rememberCoroutineScope()
    var actor by remember(workspace.id){mutableStateOf<String?>(null)}
    var rows by remember(workspace.id){mutableStateOf(emptyList<ShareApproval>())}
    var document by remember(workspace.id){mutableStateOf("")}
    var pendingId by remember(workspace.id){mutableStateOf(UUID.randomUUID().toString())}
    var consent by remember(workspace.id){mutableStateOf(false)}
    var busy by remember(workspace.id){mutableStateOf(false)}
    var notice by remember(workspace.id){mutableStateOf("")}
    var decision by remember(workspace.id){mutableStateOf<Pair<ShareApproval,String>?>(null)}
    suspend fun reload(){
        busy=true
        try{
            val identity=api.approvalIdentity()
            rows=api.approvals(workspace.id);actor=identity;notice=""
        }catch(e:CancellationException){throw e}
        catch(_:Exception){actor=null;rows=emptyList();notice="Approvals unavailable or access denied."}
        finally{busy=false}
    }
    LaunchedEffect(workspace.id){reload()}
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp),modifier=Modifier.fillMaxWidth()){
        item{
            OutlinedButton(onBack,enabled=!busy){Text("Back")}
            Text("Exact-content approvals",style=MaterialTheme.typography.titleLarge)
            Text("An independent administrator reviews the metadata and digest. Only the requester can explicitly publish approved content.")
            OutlinedButton({scope.launch{reload()}},enabled=!busy){Text("Refresh approvals")}
            if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
            if(notice.isNotEmpty())Text(notice)
            if(actor!=null&&workspace.role!="viewer"){
                OutlinedTextField(document,{document=it;pendingId=UUID.randomUUID().toString();consent=false},
                    label={Text("Private document UUID")},enabled=!busy)
                Row{Checkbox(consent,{consent=it},enabled=!busy);Text("Consent to share this document after approval")}
                Button({
                    scope.launch{
                        busy=true
                        try{
                            api.requestShare(workspace.id,pendingId,UUID.fromString(document).toString(),checkNotNull(actor))
                            document="";consent=false;pendingId=UUID.randomUUID().toString();reload()
                        }catch(e:CancellationException){throw e}
                        catch(_:Exception){notice="Request not confirmed. Refresh or retry the same request."}
                        finally{busy=false}
                    }
                },enabled=!busy&&consent&&runCatching{UUID.fromString(document).toString()==document.lowercase()}.getOrDefault(false)){
                    Text("Request approval")
                }
            }
        }
        item {
            actor?.let { identity ->
                if(workspace.role!="viewer") key(workspace.id,identity) {
                    DeliveryPanel(api,workspace.id,identity)
                }
            }
        }
        items(rows,key={it.id}){item->
            Card(Modifier.fillMaxWidth()){
                Column(Modifier.padding(12.dp),verticalArrangement=Arrangement.spacedBy(6.dp)){
                    Text(item.title+" · "+item.state,style=MaterialTheme.typography.titleMedium)
                    Text("Document: "+item.document)
                    SelectionContainer{Text("Revision: "+item.revision+"\nDigest: "+item.digest)}
                    Text("Expires: "+item.expires)
                    if(actor!=null&&workspace.role!="viewer"){
                        if(item.requester!=actor&&workspace.role in setOf("owner","admin")&&item.state=="pending"){
                            Button({decision=item to "approve"},enabled=!busy){Text("Approve exact content")}
                            OutlinedButton({decision=item to "reject"},enabled=!busy){Text("Reject")}
                        }
                        if(item.requester==actor&&item.state in setOf("pending","approved")){
                            OutlinedButton({decision=item to "revoke"},enabled=!busy){Text("Revoke")}
                        }
                        if(item.requester==actor&&item.state=="approved"){
                            Button({decision=item to "execute"},enabled=!busy){Text("Publish to organization")}
                        }
                    }
                }
            }
        }
    }
    decision?.let{(item,operation)->
        AlertDialog(onDismissRequest={decision=null},title={Text("Confirm "+operation)},
            text={Text(item.title+"\nExact digest: "+item.digest+"\nThe server rechecks membership, expiry, revision and the digest.")},
            dismissButton={TextButton({decision=null}){Text("Cancel")}},
            confirmButton={TextButton({
                decision=null
                scope.launch{
                    busy=true
                    try{api.changeShare(workspace.id,item,operation,checkNotNull(actor));reload()}
                    catch(e:CancellationException){throw e}
                    catch(_:Exception){rows=emptyList();notice="Decision not confirmed. Refresh before another action."}
                    finally{busy=false}
                }
            }){Text(if(operation=="execute")"Publish document" else "Confirm")}})
    }
}

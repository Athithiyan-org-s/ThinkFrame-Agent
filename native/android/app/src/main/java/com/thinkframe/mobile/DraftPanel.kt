package com.thinkframe.mobile

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun DraftPanel(api:NativeApi,workspace:Workspace,onUse:(String)->Unit,onBack:()->Unit){
    val scope=rememberCoroutineScope()
    val context=LocalContext.current.applicationContext
    var authorized by remember(workspace.id){mutableStateOf(false)}
    var busy by remember(workspace.id){mutableStateOf(false)}
    var text by remember(workspace.id){mutableStateOf("")}
    var notice by remember(workspace.id){mutableStateOf("")}
    var confirm by remember(workspace.id){mutableStateOf<String?>(null)}
    var imported by remember(workspace.id){mutableStateOf<String?>(null)}
    suspend fun unlock(){
        if(busy)return
        busy=true;authorized=false;text=""
        try{
            text=api.unlockDraft(workspace.id)?:""
            authorized=true;notice="Draft unlocked on this device."
        }catch(e:CancellationException){throw e}
        catch(_:Exception){notice="Draft access unavailable. Reconnect and verify workspace membership."}
        finally{busy=false}
    }
    LaunchedEffect(workspace.id){unlock()}
    val chooser=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){ uri->
        if(uri!=null&&authorized&&!busy){
            scope.launch{
                busy=true
                try{
                    val value=withContext(Dispatchers.IO){DeviceDraftStore.readSelectedFile(context,uri)}
                    if(text.isEmpty())text=value else imported=value
                    notice="File read locally. No upload performed."
                }catch(e:CancellationException){throw e}
                catch(_:Exception){notice="Cannot read file. Choose supported UTF-8 text within 32 KiB."}
                finally{busy=false}
            }
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
        OutlinedButton(onBack,enabled=!busy){Text("Back")}
        Text("Private device draft",style=MaterialTheme.typography.titleLarge)
        Text("Unlock with current membership once. Edit offline while this screen is open. One explicitly saved draft uses Android Keystore encryption and a seven-day access limit. Signing out clears it.")
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        if(notice.isNotEmpty())Text(notice)
        if(!authorized)Button({scope.launch{unlock()}},enabled=!busy){Text("Unlock draft")}
        else{
            val valid=DeviceDraftStore.validText(text)
            OutlinedTextField(text,{text=it},label={Text("Private draft text")},modifier=Modifier.fillMaxWidth(),minLines=6,maxLines=12,enabled=!busy)
            Text("${text.encodeToByteArray().size} / 32768 UTF-8 bytes")
            if(!valid)Text("Unsupported control characters or byte limit exceeded.")
            OutlinedButton({chooser.launch(arrayOf("text/*","application/csv"))},enabled=!busy){Text("Choose text, Markdown or CSV")}
            Button({confirm="save"},enabled=!busy&&valid&&text.isNotBlank()){Text("Save encrypted draft")}
            OutlinedButton({confirm="clear"},enabled=!busy){Text("Clear saved draft")}
            Button({onUse(text)},enabled=!busy&&valid&&text.isNotBlank()&&text.encodeToByteArray().size<=4096){Text("Use as local chat prompt")}
            Text("Using this draft only fills the local chat form. A separate Send action and current server authorization are required.")
        }
    }
    confirm?.let{action->
        AlertDialog(onDismissRequest={confirm=null},
            title={Text(if(action=="save")"Replace the one saved device draft?" else "Clear this workspace's saved draft?")},
            text={Text(if(action=="save")"This replaces any previously saved draft on this device, including one from another workspace." else "This removes the saved draft for the current account and workspace.")},
            dismissButton={TextButton({confirm=null}){Text("Cancel")}},
            confirmButton={TextButton({
                confirm=null
                scope.launch{
                    busy=true
                    try{
                        if(action=="save"){api.saveDraft(workspace.id,text);notice="Encrypted draft saved."}
                        else{api.clearDraft(workspace.id);text="";notice="Draft cleared."}
                    }catch(e:CancellationException){throw e}
                    catch(_:Exception){notice="Draft operation could not be confirmed."}
                    finally{busy=false}
                }
            }){Text(if(action=="save")"Save" else "Clear")}})
    }
    imported?.let{value->
        AlertDialog(onDismissRequest={imported=null},title={Text("Replace editor text with selected file?")},
            text={Text("The saved encrypted draft is not changed until you explicitly save.")},
            dismissButton={TextButton({imported=null}){Text("Cancel")}},
            confirmButton={TextButton({text=value;imported=null}){Text("Replace")}})
    }
}

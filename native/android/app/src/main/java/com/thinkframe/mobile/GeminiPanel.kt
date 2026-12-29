package com.thinkframe.mobile

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import java.util.UUID

@Composable
fun GeminiPanel(api: NativeApi, workspace: Workspace, foreground:Boolean,onBack: () -> Unit) {
    val scope=rememberCoroutineScope()
    var recovery by remember(workspace.id){mutableStateOf(false)}
    var localResult by remember(workspace.id){mutableStateOf<LocalRun?>(null)}
    var connection by remember(workspace.id) { mutableStateOf<GeminiConnection?>(null) }
    var source by remember(workspace.id){mutableStateOf<String?>(null)}
    var thread by remember(workspace.id){mutableStateOf<String?>(null)}
    var offset by remember(workspace.id){mutableStateOf(0)}
    var action by remember(workspace.id){mutableStateOf("continue")}
    var history by remember(workspace.id) { mutableStateOf(emptyList<GeminiRun>()) }
    var key by remember(workspace.id) { mutableStateOf("") }
    var capacity by remember(workspace.id){mutableStateOf<HostedEffectCapacity?>(null)}
    var objective by remember(workspace.id) { mutableStateOf<GeminiObjective?>(null) }
    var retainedObjective by remember(workspace.id){mutableStateOf<RetainedObjective?>(null)}
    var retainedID by remember(workspace.id){mutableStateOf("")}
    var forgetGroup by remember(workspace.id){mutableStateOf(false)}
    var prompt by remember(workspace.id) { mutableStateOf("") }
    var inputCap by remember(workspace.id){mutableStateOf("")}
    var totalCap by remember(workspace.id){mutableStateOf("")}
    val capsEligible=source==null&&prompt.encodeToByteArray().size<=2400
    val validCaps=(inputCap.isEmpty()&&totalCap.isEmpty())||(capsEligible&&(inputCap.isEmpty()||inputCap.toIntOrNull()?.let{it in 1..3999996}==true)&&(totalCap.isEmpty()||totalCap.toIntOrNull()?.let{it in 2..4001280}==true))
    var consent by remember(workspace.id) { mutableStateOf(false) }
    var pending by remember(workspace.id) { mutableStateOf<String?>(null) }
    var notice by remember(workspace.id) { mutableStateOf("") }
    var available by remember(workspace.id) { mutableStateOf(false) }
    var busy by remember(workspace.id) { mutableStateOf(false) }
    var disconnect by remember(workspace.id) { mutableStateOf(false) }
    var remove by remember(workspace.id) { mutableStateOf<GeminiRun?>(null) }
    var streamNotice by remember(workspace.id){mutableStateOf("")}
    var runAlerts by remember(workspace.id){mutableStateOf(false)}
    val notificationContext=LocalContext.current

    var alternatives by remember(workspace.id){ mutableStateOf(emptyList<GeminiAlternative>()) }
    var priority by remember(workspace.id){mutableStateOf("bound")}
    var routingSource by remember(workspace.id){ mutableStateOf<String?>(null) }
    var unresolved by remember(workspace.id){ mutableStateOf<String?>(null) }
    var selected by remember(workspace.id){ mutableStateOf(emptyList<String>()) }
    var comparison by remember(workspace.id){ mutableStateOf(emptyList<GeminiRun>()) }
    var excerpt by remember(workspace.id){ mutableStateOf("") }
    val formats=previewFormats
    val officePicker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){ uri ->
        if(uri!=null && !busy && pending==null && uri.scheme=="content")scope.launch{
            busy=true;excerpt="";consent=false;recovery=false
            try{
                excerpt=api.documentPreview(workspace.id,notificationContext.contentResolver,uri)
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Extraction unavailable. Check file type, size and server support."}
            finally{busy=false}
        }
    }
    val picker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()){ uri ->
        if(uri!=null && !busy && pending==null && uri.scheme=="content") scope.launch {
            busy=true
            try {
                val text=withContext(Dispatchers.IO){
                    val bytes=ByteArray(4001)
                    notificationContext.contentResolver.openInputStream(uri)!!.use { input ->
                        var count=0
                        while(count<bytes.size) {
                            val size=input.read(bytes,count,bytes.size-count)
                            if(size<0) break
                            require(size>0)
                            count+=size
                        }
                        require(count in 1..4000)
                        bytes.decodeToString(0,count,throwOnInvalidSequence=true)
                    }
                }
                val draft=prompt+"\n\nAttached text:\n"+text
                require('\u0000' !in text && draft.encodeToByteArray().size <= (if(source!=null && action=="continue") 2000 else 4000))
                consent=false;recovery=false;prompt=draft
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="File not added. Choose UTF-8 text within the remaining prompt budget."}
            finally{busy=false}
        }
    }

    var review by remember(workspace.id,source,prompt,action){mutableStateOf<org.json.JSONObject?>(null)}
    fun prepare(run:GeminiRun,mode:String) {
        review=null
        recovery=false
        action=mode
        source=run.id
        consent=false
        prompt=if(mode=="continue") "" else run.prompt
    }
    suspend fun reload() {
        routingSource=null;alternatives=emptyList();comparison=emptyList();selected=emptyList()
        busy=true; connection=null; history=emptyList(); available=false;streamNotice=""
        try {
            try { connection=api.geminiConnection(workspace.id) }
            catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Connection unavailable."}
            history=api.geminiRuns(workspace.id,thread,offset); available=true
            if(pending!=null && history.any { it.id==pending }) {pending=null;source=null;thread=null;offset=0;prompt="";inputCap="";totalCap="";consent=false;recovery=false}
            notice=if(connection==null)"Connection unavailable." else ""
        } catch(e:CancellationException){throw e}
        catch(_:Exception){notice="Gemini history unavailable. No automatic retry."}
        finally{busy=false}
    }
    fun openObjective(root:String,digest:String?=null,stop:Boolean=false,pair:SiblingBatch?=null) {
        scope.launch {
            if(busy)return@launch
            busy=true
            try{
                localResult=null
                val current=if(pair!=null)api.approveSiblings(workspace.id,root,pair) else api.objective(workspace.id,root,digest,stop)
                objective=current
                retainedID=root;retainedObjective=null
                if(current.localJob!=null){
                    try { localResult=api.recoveryRun(workspace.id,current) }
                    catch(e:CancellationException){throw e}
                    catch(_:Exception){notice="Saved local recovery unavailable or expired."}
                }
                if(digest!=null||pair!=null)reload()
            }catch(e:CancellationException){throw e}
            catch(_:Exception){objective=null;retainedID=root;retainedObjective=null;notice="Objective unavailable. Inspect retained activity by ID; no request will be replayed."}
            finally{busy=false}
        }
    }
    fun inspectRetained(root:String){
        if(busy)return
        scope.launch{
            busy=true;retainedObjective=null
            try{
                retainedID=UUID.fromString(root.trim()).toString()
                retainedObjective=api.retainedObjective(workspace.id,retainedID)
                objective=null;localResult=null
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="No retained activity confirmed. No request has been replayed."}
            finally{busy=false}
        }
    }
    LaunchedEffect(workspace.id){reload()}
    val watched=if(foreground&&!busy)history.firstOrNull{it.active||it.answerState=="accounting_pending"}else null
    LaunchedEffect(workspace.id,watched?.id){
        val initial=watched?:return@LaunchedEffect
        streamNotice="Following verified run snapshots."
        try{
            repeat(6){
                if(!foreground||busy||history.none{it.id==initial.id&&(it.active||it.answerState=="accounting_pending")})return@LaunchedEffect
                api.watchGeminiRun(workspace.id,initial){row->
                    if(foreground&&!busy){
                        val wasPending=history.any{it.id==row.id&&(it.active||it.answerState=="accounting_pending")}
                        history=history.map{if(it.id==row.id)row else it}
                        if(!row.active&&row.answerState!="accounting_pending"){
                            streamNotice="Run state updated: "+row.state
                            if(wasPending&&runAlerts)RunNotifications.post(notificationContext)
                        }
                    }
                }
                delay(500)
            }
            streamNotice="Live update window ended. Refresh to follow again."
        }catch(e:CancellationException){throw e}
        catch(_:SecurityException){history=emptyList();available=false;streamNotice="Run access unavailable. Refresh."}
        catch(_:Exception){streamNotice="Live updates unavailable. Refresh history."}
    }
    LazyColumn(Modifier.fillMaxWidth(),verticalArrangement=Arrangement.spacedBy(8.dp)) {
        item {
            OutlinedButton(onBack,enabled=!busy){Text("Back")}
            if(thread!=null){
                OutlinedButton({thread=null;offset=0;scope.launch{reload()}},enabled=!busy){Text("Recent history")}
                OutlinedButton({offset-=10;scope.launch{reload()}},enabled=!busy&&offset>0){Text("Newer turns")}
                OutlinedButton({offset+=10;scope.launch{reload()}},enabled=!busy&&offset<90&&history.size==10){Text("Older turns")}
            }
            Text("Gemini",style=MaterialTheme.typography.titleLarge)
            Text("Your key is sent only to the configured secure server and is not stored on this device. Verification alone does not authorize inference.")
            OutlinedButton({scope.launch{reload()}},enabled=!busy){Text("Refresh connection and history")}
            if(busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if(notice.isNotEmpty()) Text(notice)
            if(streamNotice.isNotEmpty())Text(streamNotice)
            RunNotificationControl(runAlerts){runAlerts=it}
            connection?.let { c->
                Text(c.state.replace('_',' ')+" · "+(c.model?:"No model"))
                if(workspace.role!="viewer"){
                    OutlinedTextField(key,{key=it},label={Text("Gemini API key")},visualTransformation=PasswordVisualTransformation(),
                        modifier=Modifier.fillMaxWidth(),singleLine=true,enabled=!busy)
                    Button({
                        val value=key;key=""
                        scope.launch {
                            busy=true
                            try { connection=api.saveGeminiConnection(workspace.id,c.revision,value);notice="Key saved; verification pending." }
                            catch(e:CancellationException){throw e}
                            catch(_:Exception){connection=null;notice="Save outcome unavailable. Refresh before retrying."}
                            finally{busy=false}
                        }
                    },enabled=!busy&&key.length in 16..4096){Text("Save or replace key")}
                    if(c.state!="disconnected") OutlinedButton({disconnect=true},enabled=!busy){Text("Disconnect key")}
                }
            }
            Text("One authorized Gemini model. Replies are released only after independent zero-cost verification. No paid fallback.")
            Text("Hosted jobs remain single-flight. Policy status is not a grant. Uncertain effects occupy capacity until independently reconciled.")
            OutlinedButton({
                scope.launch {
                    busy=true;capacity=null
                    try {capacity=api.hostedEffectCapacity(workspace.id)}
                    catch(e:CancellationException){throw e}
                    catch(_:Exception){notice="Hosted dispatch policy unavailable."}
                    finally{busy=false}
                }
            },enabled=!busy&&available){Text("Read dispatch policy")}
            capacity?.let{ snapshot->
                Text("Revision "+snapshot.revision+" · "+snapshot.status)
                snapshot.validUntil?.let{Text("Valid until "+it)}
                Text("Your workspace: "+snapshot.claimed+" claimed · "+snapshot.uncertain+" uncertain")
            }
            if(available&&workspace.role!="viewer"){
                pending?.let { id->
                    Text("Pending request: "+id)
                    OutlinedButton({
                        scope.launch{
                            busy=true
                            try{api.readGeminiRun(workspace.id,id);pending=null;source=null;thread=null;offset=0;prompt="";inputCap="";totalCap="";consent=false;recovery=false;reload()}
                            catch(e:CancellationException){throw e}
                            catch(_:Exception){notice="Request could not be confirmed. It may still exist."}
                            finally{busy=false}
                        }
                    },enabled=!busy){Text("Read pending request")}
                }
                OutlinedButton({picker.launch(arrayOf("text/*","application/json"))},
                    enabled=!busy&&pending==null&&(source==null||action!="regenerate")){Text("Append UTF-8 text file for review")}
                Text("Select an English PNG scan, PDF, DOCX, ODT, ODS, ODP, XLSX or PPTX up to 32 KiB to send to the workspace server for text extraction. Optional English OCR supports scanned and mixed pages in PDFs up to three pages long. Review for missing content and recognition errors. Gemini only receives text you add and approve.")
                OutlinedButton({officePicker.launch(formats.keys.toTypedArray())},
                    enabled=!busy&&pending==null&&(source==null||action!="regenerate")){Text("Select and upload for extraction")}
                if(excerpt.isNotEmpty()){
                    OutlinedTextField(excerpt,{excerpt=it},maxLines=10,label={Text("Edit extracted excerpt")})
                    val draft=prompt+"\n\nUntrusted document excerpt:\n"+excerpt
                    Text(draft.toByteArray().size.toString()+" bytes with prompt")
                    OutlinedButton({consent=false;recovery=false;prompt=draft;excerpt=""},
                        enabled=!busy && pending==null && (source==null||action!="regenerate") &&
                            draft.toByteArray().size <= (if(source!=null&&action=="continue")2000 else 4000)){
                        Text("Append excerpt to prompt")
                    }
                    TextButton({excerpt=""}){Text("Discard excerpt")}
                }
                Text("Objectives up to 2,400 bytes can start directly, with a specialist assignment or with planning. Each follow-up needs separate consent.")
                if(source!=null){
                    Text(if(action=="continue") "Include prior prompt and answer excerpts." else "New turn · "+action)
                    OutlinedButton({source=null;consent=false;prompt=""},enabled=!busy&&pending==null){Text("Start new chat")}
                }
                OutlinedTextField(prompt,{prompt=it;consent=false;recovery=false},label={Text("Prompt")},modifier=Modifier.fillMaxWidth(),enabled=!busy&&pending==null&&(source==null||action!="regenerate"))
                if(BuildConfig.HYBRID_RECOVERY=="true" && source==null && prompt.encodeToByteArray().size<=1200)Row {
                    Checkbox(recovery,{recovery=it;consent=false},enabled=!busy&&pending==null)
                    Text("Allow one saved run on the server’s local model if eligibility evidence fails before dispatch")
                }
                if(capsEligible||inputCap.isNotEmpty()||totalCap.isNotEmpty()){
                    OutlinedTextField(inputCap,{inputCap=it;consent=false},label={Text("Aggregate hosted input ceiling (optional)")},enabled=!busy&&pending==null)
                    OutlinedTextField(totalCap,{totalCap=it;consent=false},label={Text("Aggregate hosted total ceiling (optional)")},enabled=!busy&&pending==null)
                    Text("Blank uses the model-derived limit. Unsettled claims count in full; separate local recovery is not included.")
                    if(!capsEligible)Text("Clear the ceilings to submit a direct request or continuation.")
                }
                source?.let { parent ->
                    OutlinedButton({
                        scope.launch {
                            busy=true;review=null;consent=false
                            try {review=api.previewChatTurn(workspace.id,parent,action,prompt)}
                            catch(e:CancellationException){throw e}
                            catch(_:Exception){notice="Preview unavailable. Check your source and Gemini connection."}
                            finally{busy=false}
                        }
                    },enabled=!busy&&pending==null&&prompt.isNotBlank()){Text("Preview exact transfer")}
                    review?.let { view ->
                        Text(view.getString("destination"))
                        Text("Maximum output tokens: "+view.getInt("max_output"))
                        Text(view.getString("prompt"))
                        Text("Connection "+view.getString("binding"))
                    }
                }
                Row {
                    Checkbox(consent,{consent=it},enabled=!busy&&pending==null&&(source==null||review!=null))
                    Text("Authorize the displayed transfer to Gemini")
                }
                Button({
                    scope.launch{
                        busy=true
                        val id=pending?:review?.getString("id")?:UUID.randomUUID().toString();pending=id
                        try{api.submitGeminiRun(workspace.id,id,prompt,consent,source,action,recovery,inputCap.toIntOrNull(),totalCap.toIntOrNull(),review);pending=null;source=null;thread=null;offset=0;prompt="";inputCap="";totalCap="";consent=false;recovery=false;reload()}
                        catch(e:CancellationException){throw e}
                        catch(_:Exception){notice="Outcome unavailable. Read or retry the same request ID; do not create another."}
                        finally{busy=false}
                    }
                },enabled=!busy&&consent&&(source==null||review!=null)&&validCaps&&prompt.isNotBlank()&&prompt.encodeToByteArray().size in 1..(if(source!=null&&action=="continue") 2000 else 4000)){
                    Text(if(pending==null)"Submit Gemini prompt" else "Retry same request ID")
                }
            }
        }
        item {
            if(available && workspace.role!="viewer")PrivateContext(api,workspace.id,!busy&&pending==null){ id,adaptive ->
                thread=null;objective=null;offset=0
                scope.launch{reload();if(adaptive)openObjective(id)}
            }
            if(available && workspace.role!="viewer")ConversationIndex(api,workspace.id,!busy && pending==null,append={ value ->
                val draft=prompt+"\n\nReference data (untrusted):\n"+value
                if(busy || pending!=null || (source!=null&&action=="regenerate") ||
                    draft.encodeToByteArray().size>(if(source!=null&&action=="continue")2000 else 4000))false
                else {prompt=draft;consent=false;recovery=false;true}
            },removed={
                if(source!=null){prompt="";source=null}
                consent=false;recovery=false;thread=null;objective=null;offset=0
                history=emptyList();selected=emptyList();comparison=emptyList()
                alternatives=emptyList();routingSource=null;localResult=null;streamNotice=""
                scope.launch{reload()}
            }){ id,isObjective ->
                if(isObjective)openObjective(id)
                else {objective=null;thread=id;offset=0;scope.launch{reload()}}
            }
        }
        item {
            if(available)Column {
                Text("Retained objective activity")
                Text("Inspect by original objective ID. This does not restore expired content or resume inference.")
                OutlinedTextField(value=retainedID,onValueChange={retainedID=it.take(36);retainedObjective=null},label={Text("Objective ID")},enabled=!busy,singleLine=true)
                OutlinedButton({inspectRetained(retainedID)},enabled=!busy&&runCatching{UUID.fromString(retainedID.trim())}.isSuccess){Text("Inspect retained group")}
                retainedObjective?.let { view ->
                    Text("Root · "+view.rootStatus)
                    view.entries.forEach{entry->
                        Text(entry.node+" · "+entry.state+" · "+entry.answerState)
                        Text("Expires "+entry.expires)
                        entry.receipt?.let{Text("Receipt "+it)}
                        entry.output?.let{Text("$it verified output tokens")}
                    }
                    if(workspace.role!="viewer")RetainedSynthesis(api,view,!busy)
                    if(view.rootStatus=="retained")OutlinedButton({openObjective(view.root)},enabled=!busy){Text("Open retained root")}
                    OutlinedButton({forgetGroup=true},enabled=!busy&&view.deletable){Text("Forget retained objective group")}
                }
            }
        }
        item {
            if(available) objective?.let { view ->
                if((view.reason==null && (view.state in setOf("ready","waiting") ||
                    view.localOutcome=="pending" || view.localJob!=null))||view.reason=="budget_unavailable") OutlinedButton({
                    openObjective(view.root,stop=true)
                },enabled=!busy){Text("Stop objective permanently")}
                Column {
                    Text("Objective · "+view.state)
                    Text(view.task)
                    view.budget?.let{Text("Output ceiling "+it.limit+" · "+it.reserved+" reserved · "+it.released+" verified. Support "+it.supportReserved+" / "+it.supportLimit)}
                    view.tokenBudget?.let{Text("Shared input "+it.inputCharged+" / "+it.inputLimit+" tokens. Shared total "+it.totalCharged+" / "+it.totalLimit+". Verified "+it.verifiedTotal+"; "+it.unsettled+" conservatively charged reservations.")}
                    view.reason?.let { Text(it.replace('_',' ')) }
                    view.localOutcome?.let { Text("Local recovery · "+it) }
                    localResult?.takeIf { it.id==view.localJob }?.let { run ->
                        Text("Local model · "+run.state)
                        run.answer?.let { SelectionContainer { Text(it) } }
                        run.error?.let { Text(it) }
                    }
                    view.steps.forEach { (node,run) ->
                        Text(node+" · "+run.answerState)
                        if(node=="answer")run.answer?.let{ Text(it) }
                    }
                    view.siblings?.let { pair ->
                        if(workspace.role!="viewer"){
                            var approved by remember(view.root,pair.revision,pair.children.map{it.digest}){mutableStateOf(emptySet<String>())}
                            Text("Optional specialist pair. Each request requires separate consent.")
                            pair.children.forEach{child->
                                Text(child.role+" · "+child.model+" · up to "+child.maximum+" tokens")
                                SelectionContainer{Text(child.prompt)}
                                Row {
                                    Checkbox(checked=approved.contains(child.digest),onCheckedChange={checked->
                                        approved=if(checked)approved+child.digest else approved-child.digest
                                    },enabled=!busy)
                                    Text("Authorize this exact specialist request")
                                }
                            }
                            Button({approved=emptySet();openObjective(view.root,pair=pair)},
                                enabled=!busy&&pair.children.all{approved.contains(it.digest)}){Text("Authorize both requests")}
                        }
                    }
                    view.next?.let { proposal ->
                        Text(proposal.model+" · "+proposal.role+" · up to "+proposal.maximum+" tokens")
                        if(proposal.sources.isNotEmpty())Text("Uses released excerpts from "+proposal.sources.joinToString())
                        SelectionContainer { Text(proposal.prompt) }
                        Button({openObjective(view.root,proposal.digest)},enabled=!busy && workspace.role!="viewer"){
                            Text("Authorize this Gemini request")
                        }
                    }
                    OutlinedButton({inspectRetained(view.root)},enabled=!busy){Text("Inspect retained group")}
                    OutlinedButton({openObjective(view.root)},enabled=!busy){Text("Refresh objective")}
                    OutlinedButton({objective=null},enabled=!busy){Text("Close activity")}
                }
            }
        }
        item {
            Column {
                unresolved?.let { id ->
                    Text("Unconfirmed alternate request " + id)
                    OutlinedButton({ scope.launch {
                        busy=true
                        try {api.readGeminiRun(workspace.id,id);unresolved=null;thread=null;offset=0;reload()}
                        catch(e:CancellationException){throw e}
                        catch(_:Exception){notice="No confirmation. The request may still exist."}
                        finally{busy=false}
                    } },enabled=!busy){Text("Read request before sending another")}
                }
                if(selected.isNotEmpty()){
                    Button({ scope.launch {
                        busy=true;comparison=emptyList()
                        try { comparison=api.compareGemini(workspace.id,selected) }
                        catch(e:CancellationException){throw e}
                        catch(_:Exception){notice="Comparison unavailable. Refresh to check retention and release."}
                        finally{busy=false}
                    } }, enabled=!busy && selected.size>=2){Text("Compare selected ("+selected.size+")")}
                    TextButton({selected=emptyList();comparison=emptyList()},enabled=!busy){Text("Clear comparison")}
                    if(comparison.any{it.prompt!=comparison.first().prompt || it.maxOutput!=comparison.first().maxOutput}){
                        Text("Prompts or output limits differ. Account for this when comparing usage and timing.")
                    }
                    if(comparison.size>3)Text("Select up to three answers for local synthesis.")
                    if(comparison.size in 2..3)key(workspace.id,comparison.map{it.id}){
                        LocalSynthesis(api,workspace.id,comparison,!busy)
                    }
                    if(comparison.isNotEmpty())key(workspace.id,comparison.map{it.id}){
                        ComparisonRatings(comparison)
                    }
                    comparison.forEach { result ->
                        Text(result.model,style=MaterialTheme.typography.titleMedium)
                        Text(result.prompt)
                        SelectionContainer{Text(result.answer.orEmpty())}
                        Text(result.totalTokens.toString()+" total tokens")
                        result.timing?.let { Text(it) }
                        result.receipt?.let { SelectionContainer{Text(it)} }
                        result.queueMs?.let { Text(it.toString()+" ms from queue to answer") }
                    }
                }
            }
        }
        items(history,key={it.id}){run->
            Card(Modifier.fillMaxWidth()){
                Column(Modifier.padding(12.dp),verticalArrangement=Arrangement.spacedBy(6.dp)){
                    Text(run.state.replace('_',' '),style=MaterialTheme.typography.titleMedium)
                    Text(run.model)
                    Text(run.prompt)
                    if(thread==null) OutlinedButton({thread=run.id;offset=0;scope.launch{reload()}},enabled=!busy){Text("Show conversation")}
                    if(!busy&&pending==null&&workspace.role!="viewer"&&run.state in setOf("succeeded","failed","cancelled")&&run.answerState!="accounting_pending"){
                        if(run.answerState=="available") OutlinedButton({prepare(run,"continue")}){Text("Continue from this answer")}
                        if(run.answerState=="available") OutlinedButton({
                            comparison=emptyList()
                            selected=if(run.id in selected) selected-run.id else selected+run.id
                        },enabled=run.id in selected || selected.size<4){
                            Text(if(run.id in selected) "Remove from comparison" else "Select for comparison")
                        }
                        if(unresolved==null && (run.state=="failed" || run.answerState=="available")){
                            Text("Rank alternatives by")
                            mapOf("bound" to "Input bound","first" to "Time to first text","elapsed" to "Stream duration",
                                "tokens" to "Settled tokens","completion" to "Lowest truncation rate").forEach{(key,label)->
                                FilterChip(key==priority,{priority=key;routingSource=null;alternatives=emptyList()},
                                    {Text(label)},enabled=!busy)
                            }
                            OutlinedButton({scope.launch {
                                if(busy)return@launch
                                busy=true;routingSource=null
                                try{alternatives=api.alternatives(workspace.id,run,priority);routingSource=run.id}
                                catch(e:CancellationException){throw e}
                                catch(_:Exception){notice="Route eligibility unavailable."}
                                finally{busy=false}
                            }}){Text("Find eligible Gemini alternatives")}
                            if(routingSource==run.id){
                                if(alternatives.isEmpty()) Text("No separately authorized alternative is available.")
                                if(alternatives.isNotEmpty())Text("Performance ranking uses at least three releases at the same output limit with half to twice the prompt bytes.")
                                alternatives.forEach { option ->
                                    if(option.timing.isNotEmpty())Text(option.timing)
                                    Text("Up to "+option.inputBound+" input and "+run.maxOutput+" output tokens")
                                    Button({scope.launch {
                                        if(busy || unresolved!=null || routingSource!=run.id)return@launch
                                        val id=UUID.randomUUID().toString()
                                        busy=true;unresolved=id;routingSource=null
                                        try{
                                            api.authorizeAlternative(workspace.id,run,option,id)
                                            unresolved=null;thread=null;offset=0;reload()
                                        }catch(e:CancellationException){throw e}
                                        catch(_:Exception){notice="Reroute outcome unknown. Read the request before retrying."}
                                        finally{busy=false}
                                    }}){Text("Authorize this exact prompt on "+option.model)}
                                }
                            }
                        }
                        OutlinedButton({prepare(run,"edit")}){Text("Edit as new turn")}
                        OutlinedButton({prepare(run,"regenerate")}){Text("Prepare regeneration")}
                    }
                    if(run.prompt.contains("\"schema\":\"thinkframe.objective.v1\"") &&
                       run.prompt.contains("\"root\":\""+run.id+"\"")){
                        OutlinedButton({openObjective(run.id)},enabled=!busy){Text("Open objective")}
                    }
                    if(run.answerState=="accounting_pending")Text("Awaiting independent cost verification.")
                    run.receipt?.let { SelectionContainer{Text(it)} }
                    run.answer?.let{SelectionContainer{Text(it)};Text("${run.outputTokens} output tokens · independently verified zero cost")}
                    run.error?.let{Text(it)}
                    if(run.active){
                        OutlinedButton({
                            scope.launch{
                                busy=true
                                try{api.cancelGeminiRun(workspace.id,run.id);reload()}
                                catch(e:CancellationException){throw e}
                                catch(_:Exception){notice="Cancel outcome unavailable. Refresh history."}
                                finally{busy=false}
                            }
                        },enabled=!busy){Text("Cancel")}
                    } else OutlinedButton({remove=run},enabled=!busy){Text("Forget run")}
                }
            }
        }
    }
    if(forgetGroup)AlertDialog(onDismissRequest={forgetGroup=false},
        title={Text("Forget retained objective group?")},text={Text("Permanently remove the displayed retained requests? Accounting and audit evidence remain.")},
        confirmButton={TextButton(onClick={
            forgetGroup=false
            val view=retainedObjective
            if(view!=null && !busy && view.root==retainedID)scope.launch{
                busy=true
                try{
                    api.forgetRetainedObjective(workspace.id,view)
                    retainedObjective=null;retainedID="";objective=null;localResult=null
                    thread=null;offset=0;history=emptyList();comparison=emptyList();selected=emptyList();source=null;prompt="";consent=false
                    reload()
                    notice="Retained objective group removed. Accounting evidence remains."
                }catch(e:CancellationException){throw e}
                catch(_:Exception){retainedObjective=null;notice="Deletion not confirmed. Inspect the retained group again."}
                finally{busy=false}
            }
        }){Text("Forget displayed requests")}},dismissButton={TextButton(onClick={forgetGroup=false}){Text("Cancel")}})
    if(disconnect)AlertDialog(onDismissRequest={disconnect=false},title={Text("Disconnect Gemini key?")},
        text={Text("The connection is revoked on the server. Accounting evidence remains.")},
        dismissButton={TextButton({disconnect=false}){Text("Cancel")}},
        confirmButton={TextButton({
            disconnect=false
            connection?.let{c->
                scope.launch{
                    busy=true
                    try{connection=api.disconnectGeminiConnection(workspace.id,c.revision);notice="Disconnected."}
                    catch(e:CancellationException){throw e}
                    catch(_:Exception){connection=null;notice="Disconnect outcome unavailable. Refresh."}
                    finally{busy=false}
                }
            }
        }){Text("Disconnect")}})
    remove?.let{run->
        AlertDialog(onDismissRequest={remove=null},title={Text("Forget this run?")},text={Text("Delete the saved prompt and answer; accounting evidence is retained.")},
            dismissButton={TextButton({remove=null}){Text("Cancel")}},confirmButton={TextButton({
                remove=null
                scope.launch{
                    busy=true
                    try{objective=null;thread=null;offset=0;api.forgetGeminiRun(workspace.id,run.id);reload()}
                    catch(e:CancellationException){throw e}
                    catch(_:Exception){notice="Forget outcome unavailable. Refresh history."}
                    finally{busy=false}
                }
            }){Text("Forget")}})
    }
}

@Composable
private fun ComparisonRatings(answers:List<GeminiRun>) {
    val criteria=listOf("Accuracy","Completeness","Clarity","Relevance","Instruction following")
    val scores=remember{mutableStateMapOf<Pair<String,String>,Int>()}
    var preferred by remember{mutableStateOf<String?>(null)}
    var expanded by remember{mutableStateOf(false)}
    TextButton({expanded=!expanded}){Text(if(expanded)"Hide ratings" else "Rate these answers")}
    if(!expanded)return
    Text("Your ratings stay in this view. Use 1 for poor and 5 for excellent. Verify claims before rating accuracy.")
    answers.forEachIndexed { index,answer->
        val label="Answer ${index+1} · ${answer.model}"
        val points=criteria.mapNotNull{scores[answer.id to it]}
        Text(label,style=MaterialTheme.typography.titleMedium)
        FilterChip(preferred==answer.id,{preferred=if(preferred==answer.id)null else answer.id},
            {Text("My preferred answer")})
        criteria.forEach { criterion->
            val key=answer.id to criterion
            var open by remember{mutableStateOf(false)}
            Box {
                OutlinedButton({open=true}){Text(criterion+" · "+(scores[key]?.toString()?:"Unrated"))}
                DropdownMenu(open,{open=false}){
                    (0..5).forEach { score->
                        DropdownMenuItem(text={Text(if(score==0)"Unrated" else score.toString())},onClick={
                            if(score==0)scores.remove(key) else scores[key]=score
                            open=false
                        })
                    }
                }
            }
        }
        Text(if(points.size==criteria.size)"Total: ${points.sum()} / 25" else "${points.size} of 5 rated")
    }
    TextButton({scores.clear();preferred=null}){Text("Reset ratings")}
}

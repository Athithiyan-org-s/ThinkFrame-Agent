package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject

private data class RootBudgetField(val key:String,val resource:String,val label:String,val unit:String,val scale:Long,val minimum:Long,val maximum:Long){
    val ledgerUnit:String get()=if(scale==1000L)"milliseconds" else unit
}
private val rootBudgetFields=listOf(
    RootBudgetField("local_input_tokens","local_input","Local input","tokens",1,1,65536),
    RootBudgetField("local_output_tokens","local_output","Local output","tokens",1,1,5120),
    RootBudgetField("gemini_total_tokens","gemini_total","Gemini total","tokens",1,2,4001280),
    RootBudgetField("media_requests","media_requests","Media requests","operations",1,1,14),
    RootBudgetField("media_wall_seconds","media_generation_wall","Media processing wall time","seconds",1000,1,3220),
    RootBudgetField("media_cpu_seconds","media_cpu_budget","Media CPU budget","seconds",1000,1,6160),
    RootBudgetField("media_storage_bytes","media_storage","Media storage","bytes",1,44,7340032),
)
private fun resourceNumber(row:JSONObject,key:String):Long? {
    require(row.has(key))
    if(row.isNull(key))return null
    val value=row.get(key)
    require(value is Int || value is Long)
    return (value as Number).toLong().also{require(it>=0)}
}
private fun resourceAmount(value:Long?,unit:String):String=if(value==null)"Not reported" else
    "$value $unit"+(if(unit=="milliseconds")" ("+java.math.BigDecimal.valueOf(value,3).stripTrailingZeros().toPlainString()+" seconds)" else "")
private fun resourceLabel(value:String)=value.replace('_',' ')
private fun resourceRows(value:JSONObject,key:String)=value.getJSONArray(key).let{array->(0 until array.length()).map{array.getJSONObject(it)}}

private fun validateRootResources(value:JSONObject,workspace:String,actor:String,root:String){
    val units=setOf("tokens","milliseconds","bytes","operations","slots","effects")
    val bases=setOf("durable_job","database_clock","tokenizer_reservation","provider_usage","provider_lifecycle","compute_lease","worker_monotonic_clock","workflow_receipt","private_artifact","execution_ceiling")
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getString("root_id")==root &&
        checkNotNull(resourceNumber(value,"budget_revision")) in 0L..64L && Regex("^[a-f0-9]{64}$").matches(value.getString("budget_digest")) &&
        (value.isNull("graph_digest") || Regex("^[a-f0-9]{64}$").matches(value.getString("graph_digest"))) &&
        value.getString("history_scope")=="retained_records" && value.has("hardware_utilization") && value.isNull("hardware_utilization") &&
        value.getString("hardware_utilization_status")=="not_reported")
    require(value.get("media_history_uncertain") is Boolean)
    val limits=resourceRows(value,"limits");val totals=resourceRows(value,"totals");val records=resourceRows(value,"records")
    val count=checkNotNull(resourceNumber(value,"records_total"))
    require(limits.size<=24 && totals.size<=64 && records.size.toLong()==minOf(512L,count) &&
        value.getBoolean("records_truncated")== (count>records.size) && records.map{it.getString("key")}.toSet().size==records.size &&
        limits.map{it.getString("resource")+":"+it.getString("unit")}.toSet().size==limits.size &&
        totals.map{it.getString("resource")+":"+it.getString("unit")+":"+it.getString("basis")}.toSet().size==totals.size)
    limits.forEach{row->
        val ceiling=checkNotNull(resourceNumber(row,"ceiling"));val reserved=checkNotNull(resourceNumber(row,"reserved"))
        require(row.getString("unit") in units && resourceNumber(row,"remaining")==maxOf(0L,ceiling-reserved) &&
            resourceNumber(row,"overcommitted")==maxOf(0L,reserved-ceiling))
    }
    var totalCount=0L
    totals.forEach{row->
        val number=checkNotNull(resourceNumber(row,"records"));val unknown=checkNotNull(resourceNumber(row,"unobserved_records"))
        require(row.getString("unit") in units && row.getString("basis") in bases && number>0 && unknown<=number &&
            (resourceNumber(row,"observed")==null)==(unknown==number))
        resourceNumber(row,"reserved");totalCount=Math.addExact(totalCount,number)
    }
    require(totalCount==count)
    records.forEach{row->
        require(row.getString("unit") in units && row.getString("basis") in bases)
        resourceNumber(row,"reserved");resourceNumber(row,"observed");resourceNumber(row,"fence")
        resourceNumber(row,"attempt")?.let{require(it<=5)}
        require(row.isNull("receipt_digest") || Regex("^[a-f0-9]{64}$").matches(row.getString("receipt_digest")))
    }
}

@Composable
fun RootResources(api:NativeApi,workspace:String,actor:String,root:String,graphDigest:String?){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,actor,root){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var drafts by remember(owner){mutableStateOf<Map<String,String>>(emptyMap())}
    var consent by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var uncertain by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var expanded by remember(owner){mutableStateOf(false)}
    var details by remember(owner){mutableStateOf(false)}
    val parsed=drafts.mapValues{it.value.toLongOrNull()}
    val valid=rootBudgetFields.all{field->parsed[field.key]?.let{it in field.minimum..field.maximum}==true}

    fun send(action:String){
        if(busy)return
        val mutation=action=="configure";val reviewed=view
        if(mutation && (reviewed==null || reviewed.getInt("budget_revision")>=64 || uncertain || !consent || !valid))return
        val limits=JSONObject();if(mutation)rootBudgetFields.forEach{limits.put(it.key,parsed[it.key])}
        busy=true;consent=false;notice=if(mutation)"Submitting reviewed resource ceilings…" else "Reading objective resource records…"
        activeRequest=scope.launch {
            try{
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject().put("operation","root_resources").put("action",action).put("root_id",root)
                if(mutation){
                    val previous=checkNotNull(reviewed)
                    body.put("expected_revision",previous.getInt("budget_revision"))
                        .put("expected_digest",previous.getString("budget_digest")).put("limits",limits).put("consent",true)
                }
                val result=JSONObject(api.templateCommand(workspace,actor,"workflow",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                validateRootResources(result,workspace,actor,root)
                val returnedLimits=resourceRows(result,"limits")
                if(mutation){
                    require(result.getInt("budget_revision")==checkNotNull(reviewed).getInt("budget_revision")+1 && rootBudgetFields.all{field->
                        returnedLimits.any{it.getString("resource")==field.resource && it.getString("unit")==field.ledgerUnit &&
                            resourceNumber(it,"ceiling")==limits.getLong(field.key)*field.scale}
                    })
                }
                view=result;uncertain=false
                drafts=rootBudgetFields.associate{field->
                    val ceiling=returnedLimits.firstOrNull{it.getString("resource")==field.resource && it.getString("unit")==field.ledgerUnit}?.let{resourceNumber(it,"ceiling")}
                    field.key to if(ceiling!=null && ceiling%field.scale==0L)(ceiling/field.scale).toString() else ""
                }
                notice=if(mutation)"Resource budget revision confirmed. Reservations and remaining capacity are refreshed. Existing operation reviews may need renewal." else "Authoritative resource records loaded."
            }catch(error:CancellationException){throw error}
            catch(_:Exception){
                val currentActor=try{api.approvalIdentity()}catch(error:CancellationException){throw error}catch(_:Exception){null}
                if(currentOwner===owner){
                    if(currentActor!=actor){view=null;drafts=emptyMap()}
                    if(mutation)uncertain=true
                    notice=if(mutation)"Budget change is unconfirmed or reservations changed. Read current resources before another change; no retry was sent." else "Resource records are unavailable for this objective and session."
                }
            }finally{if(currentOwner===owner)busy=false}
        }
    }

    Column(verticalArrangement=Arrangement.spacedBy(8.dp)){
        OutlinedButton({expanded=!expanded},enabled=!busy){Text(if(expanded)"Hide objective resources" else "Objective resources and budget ceilings")}
        if(expanded){
            Text("Reserved capacity, process-slot occupancy, observed durations and independently reported provider usage use separate units. Missing observations remain unavailable. Hardware utilization is not reported by this ledger.")
            Button({send("read")},enabled=!busy){Text("Read current resources")}
            Text(notice)
            view?.let{current->
                SelectionContainer { Text("Objective: "+root+" · Observed: "+current.getString("observed_at")) }
                Text("Budget revision: "+current.getInt("budget_revision"))
                if(current.getBoolean("media_history_uncertain"))Text("Retained media history contains unresolved accounting. Some historical usage cannot yet be established; its resource holds remain in force.")
                SelectionContainer { Text("Budget digest: "+current.getString("budget_digest")) }
                if(graphDigest!=null && (current.isNull("graph_digest") || current.getString("graph_digest")!=graphDigest))Text("The resource snapshot belongs to a different graph revision. Refresh graph activity before reviewing another operation.")
                val limits=resourceRows(current,"limits")
                limits.forEach{row->
                    Text(resourceLabel(row.getString("resource")),style=MaterialTheme.typography.titleSmall)
                    Text("Ceiling: "+resourceAmount(resourceNumber(row,"ceiling"),row.getString("unit"))+" · Reserved: "+resourceAmount(resourceNumber(row,"reserved"),row.getString("unit"))+" · Remaining: "+resourceAmount(resourceNumber(row,"remaining"),row.getString("unit")))
                    Text("Overcommitted: "+resourceAmount(resourceNumber(row,"overcommitted"),row.getString("unit")))
                }
                val editable=!busy && !uncertain && current.getInt("budget_revision")<64
                Text("Review a resource budget revision",style=MaterialTheme.typography.titleMedium)
                Text("Execution and context transfer retain their own exact authorizations. The backend rejects stale revisions, changed reservations and ceilings below outstanding holds.")
                rootBudgetFields.forEach{field->
                    OutlinedTextField(drafts[field.key]?:"",{drafts=drafts+(field.key to it);consent=false},enabled=editable,label={Text(field.label+" ("+field.unit+")")},singleLine=true)
                    Text("Allowed range: ${field.minimum}–${field.maximum} ${field.unit}")
                }
                if(valid){
                    Text("Exact proposed ceilings",style=MaterialTheme.typography.titleSmall)
                    rootBudgetFields.forEach{Text(it.label+": "+parsed[it.key]+" "+it.unit)}
                }
                Row { Checkbox(consent,{consent=it},enabled=editable);Text("Apply these exact seven ceilings to this objective, using the displayed budget revision and reservation digest") }
                Button({send("configure")},enabled=editable && consent && valid){Text("Confirm resource budget revision")}
                if(current.getInt("budget_revision")>=64)Text("The budget revision limit has been reached. Resource reporting remains available.")
                Text("Usage by evidence source",style=MaterialTheme.typography.titleMedium)
                Text("Totals cover retained records. Partial observations include only observed records and retain their missing-record count.")
                val totals=resourceRows(current,"totals")
                if(totals.isEmpty())Text("No retained resource records were reported.")
                totals.forEach{row->
                    Text(resourceLabel(row.getString("resource"))+" · "+resourceLabel(row.getString("basis")),style=MaterialTheme.typography.titleSmall)
                    Text("Reserved: "+resourceAmount(resourceNumber(row,"reserved"),row.getString("unit"))+" · Observed: "+resourceAmount(resourceNumber(row,"observed"),row.getString("unit")))
                    Text("Unobserved records: "+row.getLong("unobserved_records")+" of "+row.getLong("records"))
                }
                OutlinedButton({details=!details}){Text("Attribution records ("+current.getJSONArray("records").length()+" of "+current.getLong("records_total")+")")}
                if(details){
                    if(current.getBoolean("records_truncated"))Text("Details are bounded to 512 records. Totals include all retained records.")
                    Text("Evidence digests identify the measured prompt, registered compute route or independently verified provider cost receipt according to each record's basis.")
                    resourceRows(current,"records").forEach{row->
                        Text(row.getString("node")+" · "+resourceLabel(row.getString("resource"))+" · "+resourceLabel(row.getString("basis")),style=MaterialTheme.typography.titleSmall)
                        SelectionContainer { Text("Job: "+row.getString("job_id")) }
                        Text("Reserved: "+resourceAmount(resourceNumber(row,"reserved"),row.getString("unit"))+" · Observed: "+resourceAmount(resourceNumber(row,"observed"),row.getString("unit")))
                        Text("State: "+resourceLabel(row.getString("state"))+" · Attempt: "+(resourceNumber(row,"attempt")?:"Not reported")+" · Fence: "+(resourceNumber(row,"fence")?:"Not reported"))
                        Text("Device: "+(if(row.isNull("device"))"Not reported" else row.getString("device")))
                        SelectionContainer { Text("Evidence digest: "+(if(row.isNull("receipt_digest"))"Not reported" else row.getString("receipt_digest"))) }
                    }
                }
            }
        }
    }
}

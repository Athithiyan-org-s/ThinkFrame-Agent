package com.thinkframe.mobile

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.OffsetDateTime
import java.util.UUID

private val entitlementFeatures=listOf("chat","comparisons","agents","knowledge","workflows","tools","local_inference","gemini_inference","speech","media","cpu_compute","gpu_compute")
private data class EntitlementLimit(val key:String,val label:String,val maximum:Long)
private val entitlementLimits=listOf(
    EntitlementLimit("daily_jobs","Workspace jobs per UTC day",100000),
    EntitlementLimit("monthly_jobs","Workspace jobs per UTC month",3100000),
    EntitlementLimit("member_daily_jobs","Jobs per member per UTC day",100000),
    EntitlementLimit("concurrent_jobs","Queued and running jobs",128),
    EntitlementLimit("local_input_tokens_monthly","Local input token reservations per UTC month",9007199254740991),
    EntitlementLimit("local_output_tokens_monthly","Local output token reservations per UTC month",9007199254740991),
    EntitlementLimit("gemini_tokens_monthly","Gemini token reservations per UTC month",9007199254740991),
    EntitlementLimit("media_jobs_monthly","Media job reservations per UTC month",3100000),
    EntitlementLimit("cpu_time_reserved_ms_monthly","CPU reserved milliseconds per UTC month",9007199254740991),
    EntitlementLimit("gpu_time_reserved_ms_monthly","GPU reserved milliseconds per UTC month",9007199254740991),
)
private fun entitlementLabel(value:String)=value.replace('_',' ')
private fun entitlementRows(value:JSONObject,key:String):List<JSONObject>{
    val rows=value.getJSONArray(key);return List(rows.length()){rows.getJSONObject(it)}
}
private fun validateEntitlement(value:JSONObject,workspace:String,actor:String,change:JSONObject?){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && value.getLong("revision")>=0 &&
        value.get("payments_enabled")==false && value.get("execution_granted")==false && value.get("can_edit") is Boolean &&
        value.getString("kind")=="internal_execution_policy" && value.getString("scope")=="additional_workspace_restrictions" &&
        value.getString("state") in setOf("unmanaged","active","renewal_due","suspended","cancelled","expired"))
    val usage=value.getJSONObject("usage")
    require(usage.getString("resource_basis")=="conservative_reserved_capacity" && usage.get("refunds_applied")==false &&
        usage.get("hardware_utilization_inferred")==false && usage.get("provider_usage_inferred")==false)
    val resources=usage.getJSONObject("resources")
    resources.keys().forEach{key->require(resources.get(key) is String && Regex("^[0-9]{1,40}$").matches(resources.getString(key)))}
    val plans=entitlementRows(value,"plans")
    require(plans.size<=64 && value.getJSONArray("history").length()<=100 && plans.map{it.getString("plan_id")}.toSet().size==plans.size &&
        value.get("restriction_only")==true && value.getInt("definition_limit")==64 && value.getInt("history_limit")==100 && value.get("history_complete") is Boolean)
    plans.forEach{item->
        val record=item.getJSONObject("record");val definition=record.getJSONObject("definition")
        require(item.getLong("revision")>0 && item.getString("plan_id")==record.getString("plan_id") &&
            item.getString("plan_id")==definition.getString("plan_id") && record.getString("state") in setOf("active","withdrawn"))
        val flags=definition.getJSONObject("features");val limits=definition.getJSONObject("limits")
        require(flags.keys().asSequence().toSet()==entitlementFeatures.toSet() && limits.keys().asSequence().toSet()==entitlementLimits.map{it.key}.toSet())
        entitlementFeatures.forEach{require(flags.get(it) is Boolean)}
        entitlementLimits.forEach{require(limits.getLong(it.key) in 0..it.maximum)}
    }
    if(change!=null)require(value.getString("command_id")==change.getString("id") && value.get("reused") is Boolean && value.getLong("revision")>change.getLong("revision"))
}

@Composable
fun WorkspaceEntitlements(api:NativeApi,workspace:String){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel()}}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var busy by remember(owner){mutableStateOf(false)}
    var uncertain by remember(owner){mutableStateOf(false)}
    var expanded by remember(owner){mutableStateOf(false)}
    var history by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var action by remember(owner){mutableStateOf("define_plan")}
    var plan by remember(owner){mutableStateOf("")}
    var entries by remember(owner){mutableStateOf<Map<String,String>>(emptyMap())}
    var flags by remember(owner){mutableStateOf<Map<String,Boolean>>(emptyMap())}
    var renewal by remember(owner){mutableStateOf("manual")}
    var review by remember(owner){mutableStateOf<JSONObject?>(null)}
    var reviewActor by remember(owner){mutableStateOf<String?>(null)}
    var confirmed by remember(owner){mutableStateOf(false)}
    var actionMenu by remember(owner){mutableStateOf(false)}
    var planMenu by remember(owner){mutableStateOf(false)}
    var renewalMenu by remember(owner){mutableStateOf(false)}
    fun clearReview(){review=null;reviewActor=null;confirmed=false}
    fun loadDraft(definition:JSONObject?){
        entries=mapOf("name" to (definition?.getString("name")?:""),"seat_limit" to (definition?.getInt("seat_limit")?:1).toString(),
            "member_limit" to (definition?.getInt("member_limit")?:1).toString(),"max_period_days" to (definition?.getInt("max_period_days")?:30).toString(),
            "period_days" to (view?.optJSONObject("subscription")?.getInt("period_days")?:30).toString(),"renewal_until" to "")+
            entitlementLimits.associate{it.key to (definition?.getJSONObject("limits")?.getLong(it.key)?:0).toString()}
        flags=entitlementFeatures.associate{it to (definition?.getJSONObject("features")?.getBoolean(it)?:false)}
        renewal="manual";clearReview()
    }
    fun send(change:JSONObject?=null){
        if(busy)return
        val prior=view
        val submitted=change?.let{JSONObject(it.toString())}
        val expectedActor=reviewActor
        if(submitted!=null && (!confirmed || uncertain || prior?.getBoolean("can_edit")!=true || expectedActor==null))return
        busy=true;confirmed=false
        activeRequest=scope.launch {
            try{
                val actor=api.approvalIdentity()
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                val body=JSONObject()
                if(submitted!=null){
                    requireNotNull(prior)
                    require(actor==expectedActor && prior.getString("actor_id")==actor && submitted.getLong("revision")==prior.getLong("revision"))
                    body.put("change",submitted)
                }
                val result=JSONObject(api.templateCommand(workspace,actor,"entitlements",body))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                validateEntitlement(result,workspace,actor,submitted)
                view=result;uncertain=false
                loadDraft(entitlementRows(result,"plans").firstOrNull{it.getString("plan_id")==plan}?.getJSONObject("record")?.getJSONObject("definition"))
                notice=if(submitted==null)"Current restrictions and retained usage loaded." else "Exact entitlement decision confirmed. Current shared billing revision is refreshed."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){
                if(submitted!=null)uncertain=true else view=null
                notice=if(submitted==null)"Entitlements unavailable for this session or workspace." else "Change unconfirmed. Refresh the ledger before another decision; no retry was sent."
            }}finally{if(currentOwner===owner){busy=false;activeRequest=null;clearReview()}}
        }
    }
    fun whole(key:String,low:Long,high:Long):Long{
        val value=entries[key]?:error("Missing value")
        require(Regex("^[0-9]{1,16}$").matches(value))
        return value.toLong().also{require(it in low..high)}
    }
    fun prepare(current:JSONObject){
        if(uncertain || !current.getBoolean("can_edit"))return
        try{
            val change=JSONObject().put("id",UUID.randomUUID().toString()).put("revision",current.getLong("revision")).put("consent",true).put("action",action)
            val chosen=entitlementRows(current,"plans").firstOrNull{it.getString("plan_id")==plan}
            if(action=="define_plan"){
                val name=(entries["name"]?:"").trim();require(name.isNotEmpty() && name.length<=80 && name.none{it.code<32 || it.code==127})
                val seats=whole("seat_limit",1,100000)
                val featureValues=JSONObject();entitlementFeatures.forEach{featureValues.put(it,flags[it]?:false)}
                val limits=JSONObject();entitlementLimits.forEach{limits.put(it.key,whole(it.key,0,it.maximum))}
                change.put("definition",JSONObject().put("plan_id",chosen?.getString("plan_id")?:UUID.randomUUID().toString())
                    .put("name",name).put("seat_limit",seats).put("member_limit",whole("member_limit",seats,100000))
                    .put("max_period_days",whole("max_period_days",1,366)).put("features",featureValues).put("limits",limits))
            }else{
                if(action in setOf("subscribe","withdraw_plan")){
                    requireNotNull(chosen);change.put("plan_id",chosen.getString("plan_id")).put("plan_revision",chosen.getLong("revision"))
                }
                if(action in setOf("subscribe","restore","renew","configure_renewal")){
                    change.put("period_days",whole("period_days",1,366)).put("renewal_mode",renewal)
                    if(renewal=="automatic"){
                        val expiry=entries["renewal_until"]?:"";OffsetDateTime.parse(expiry);change.put("renewal_until",expiry)
                    }else change.put("renewal_until",JSONObject.NULL)
                }
            }
            require(change.toString().toByteArray(Charsets.UTF_8).size<=16384)
            review=change;reviewActor=current.getString("actor_id");confirmed=false
            notice="Review the exact frozen command. Saving requires a separate confirmation."
        }catch(_:Exception){clearReview();notice="Complete all fields using whole resource units and a valid UTC renewal expiry."}
    }

    TextButton({expanded=!expanded}){Text("Workspace entitlements and subscription lifecycle")}
    if(!expanded)return
    Text("Additional backend restrictions. Active subscriptions do not authorize execution or private context transfer. Real payments remain disabled.")
    TextButton({send()},enabled=!busy){Text("Refresh entitlements")}
    Text(notice)
    view?.let{current->
        Text("State: "+entitlementLabel(current.getString("state"))+" · Shared billing revision "+current.getLong("revision"))
        val members=current.getJSONObject("members")
        Text("Members "+members.getInt("members")+", pending invitations "+members.getInt("pending_members")+"; seats "+members.getInt("seats")+", pending seats "+members.getInt("pending_seats"))
        val subscription=current.optJSONObject("subscription")
        if(subscription!=null){
            val definition=subscription.getJSONObject("definition")
            Text(definition.getString("name"),style=MaterialTheme.typography.titleMedium)
            SelectionContainer{Text("Plan "+subscription.getString("plan_id")+" · Definition revision "+subscription.getInt("definition_revision")+" · Subscription revision "+subscription.getInt("revision"))}
            Text("Member limit "+definition.getInt("member_limit")+" · Seat limit "+definition.getInt("seat_limit")+" · Expires "+subscription.getString("expires_at"))
            Text("Renewal "+subscription.getString("renewal_mode")+" · Period "+subscription.getInt("period_days")+" days · Authorized end "+(if(subscription.isNull("renewal_until"))"No automatic renewal" else subscription.getString("renewal_until")))
            Text("Configured feature restrictions. Lifecycle state and backend policy govern admission. Updating a definition does not replace this subscription snapshot.")
            entitlementFeatures.forEach{key->Text(entitlementLabel(key)+": "+if(definition.getJSONObject("features").getBoolean(key))"Enabled in definition" else "Restricted in definition")}
            entitlementLimits.forEach{field->Text(field.label+": "+definition.getJSONObject("limits").getLong(field.key))}
        }else Text("No entitlement subscription configured. Existing execution policies still apply.")
        val usage=current.getJSONObject("usage")
        Text("UTC day "+usage.getString("utc_day")+" · UTC month "+usage.getString("utc_month"))
        Text("Daily admissions "+usage.getLong("daily_jobs")+" · Monthly admissions "+usage.getLong("monthly_jobs")+" · Peak member daily admissions "+usage.getLong("peak_member_daily_jobs"))
        Text("Queued jobs "+usage.getLong("queued_jobs")+" · Running jobs "+usage.getLong("running_jobs"))
        Text("Occupied operation slots "+usage.getLong("occupied_operation_slots")+"; internal graph coordinators are excluded.")
        Text("Conservative reserved capacity. Refunds, measured hardware utilization and actual provider usage are not inferred.")
        Text("History: "+usage.getString("resource_history")+". Deleted reservations are not reconstructed. Compute scope: "+usage.getString("compute_scope"))
        val resources=usage.getJSONObject("resources")
        resources.keys().asSequence().sorted().forEach{key->Text(entitlementLabel(key)+": "+resources.getString(key)+(if(key.endsWith("_ms"))" milliseconds" else if(key.contains("tokens"))" tokens" else " jobs"))}
        current.optJSONObject("remaining")?.let{remaining->
            Text("Backend-reported remaining capacity. Remaining capacity does not establish authorization or provider readiness.")
            Text("Members "+remaining.getLong("members")+" · Seats "+remaining.getLong("seats")+" · Daily jobs "+remaining.getLong("daily_jobs")+" · Monthly jobs "+remaining.getLong("monthly_jobs")+" · Operation slots "+remaining.getLong("concurrent_jobs"))
            val remainingResources=remaining.getJSONObject("resources")
            remainingResources.keys().asSequence().sorted().forEach{key->Text(entitlementLabel(key)+": "+remainingResources.getString(key)+(if(key.endsWith("_ms"))" milliseconds" else if(key.contains("tokens"))" tokens" else " jobs"))}
        }
        TextButton({history=!history}){Text("Plan definitions and immutable administrative history")}
        if(history){
            if(!current.getBoolean("history_complete"))Text("Most recent 100 entitlement records. Earlier immutable records remain in the ledger.")
            SelectionContainer{Text(JSONObject().put("plans",current.getJSONArray("plans")).put("history",current.getJSONArray("history")).toString(2))}
        }
        if(!current.getBoolean("can_edit"))Text("Read-only. Owner authority and the entitlement write switch are required.")
        else{
            TextButton({actionMenu=true},enabled=!busy && !uncertain){Text("Action: "+entitlementLabel(action))}
            DropdownMenu(expanded=actionMenu,onDismissRequest={actionMenu=false}){
                listOf("define_plan","subscribe","withdraw_plan","configure_renewal","renew","restore","suspend","cancel","expire").forEach{item->
                    DropdownMenuItem(text={Text(entitlementLabel(item))},onClick={action=item;actionMenu=false;clearReview()})
                }
            }
            if(action in setOf("define_plan","subscribe","withdraw_plan")){
                TextButton({planMenu=true},enabled=!busy && !uncertain){Text(if(plan.isBlank())"Select definition or create a new plan" else "Plan "+plan)}
                DropdownMenu(expanded=planMenu,onDismissRequest={planMenu=false}){
                    DropdownMenuItem(text={Text(if(action=="define_plan")"Create a new definition" else "No definition selected")},onClick={plan="";planMenu=false;loadDraft(null)})
                    entitlementRows(current,"plans").forEach{item->
                        DropdownMenuItem(text={Text(item.getJSONObject("record").getJSONObject("definition").getString("name")+" · revision "+item.getLong("revision")+" · "+item.getJSONObject("record").getString("state"))},onClick={
                            plan=item.getString("plan_id");planMenu=false;loadDraft(item.getJSONObject("record").getJSONObject("definition"))
                        })
                    }
                }
            }
            if(action=="define_plan"){
                listOf("name" to "Name","seat_limit" to "Seat limit (1–100000)","member_limit" to "Member limit (at least seat limit)","max_period_days" to "Maximum period (1–366 days)").forEach{(key,label)->
                    OutlinedTextField(entries[key]?:"",{entries=entries+(key to it);clearReview()},label={Text(label)},enabled=!busy && !uncertain)
                }
                Text("A new draft starts with restricted features and zero ceilings. Choose each feature and ceiling explicitly.")
                entitlementFeatures.forEach{key->Row(verticalAlignment=Alignment.CenterVertically){
                    Checkbox(flags[key]?:false,{flags=flags+(key to it);clearReview()},enabled=!busy && !uncertain);Text(entitlementLabel(key))
                }}
                entitlementLimits.forEach{field->
                    OutlinedTextField(entries[field.key]?:"",{entries=entries+(field.key to it);clearReview()},label={Text(field.label+" (0–"+field.maximum+")")},enabled=!busy && !uncertain)
                }
            }
            if(action in setOf("subscribe","restore","renew","configure_renewal")){
                OutlinedTextField(entries["period_days"]?:"",{entries=entries+("period_days" to it);clearReview()},label={Text("Subscription period (days)")},enabled=!busy && !uncertain)
                TextButton({renewalMenu=true},enabled=!busy && !uncertain){Text("Renewal: "+renewal)}
                DropdownMenu(expanded=renewalMenu,onDismissRequest={renewalMenu=false}){
                    listOf("manual","automatic").forEach{item->DropdownMenuItem(text={Text(item)},onClick={renewal=item;renewalMenu=false;clearReview()})}
                }
                if(renewal=="automatic")OutlinedTextField(entries["renewal_until"]?:"",{entries=entries+("renewal_until" to it);clearReview()},label={Text("Exact renewal end: YYYY-MM-DDTHH:mm:ssZ")},enabled=!busy && !uncertain)
                Text("The backend enforces the selected definition and bounded renewal end. Renewal does not grant execution permission.")
            }
            Button({prepare(current)},enabled=!busy && !uncertain){Text("Review exact owner decision")}
            review?.let{pending->
                Text("Actor "+reviewActor+" · Workspace "+workspace+" · Shared billing revision "+pending.getLong("revision"))
                SelectionContainer{Text(pending.toString(2))}
                Row(verticalAlignment=Alignment.CenterVertically){Checkbox(confirmed,{confirmed=it},enabled=!busy && !uncertain);Text("Approve this exact change, including any displayed automatic renewal end")}
                Button({send(pending)},enabled=!busy && !uncertain && confirmed){Text("Record confirmed entitlement decision")}
            }
        }
    }
}

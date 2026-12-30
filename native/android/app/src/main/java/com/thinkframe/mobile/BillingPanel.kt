package com.thinkframe.mobile

import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID

private data class BillingPending(val actor:String,val id:String,val revision:Int,val action:String,val label:String,
    val invoice:String?,val digest:String?,val command:String)
private data class BillingExport(val actor:String,val name:String,val bytes:ByteArray)
private fun billingRows(value:JSONArray,limit:Int):List<JSONObject>{
    require(value.length()<=limit);return List(value.length()){value.getJSONObject(it)}
}
private fun billingNullable(value:JSONObject,key:String):String?=if(value.isNull(key))null else value.getString(key)
private fun billingInvoice(value:JSONObject,workspace:String){
    val terms=value.getJSONObject("snapshot")
    require(value.getString("workspace_id")==workspace && UUID.fromString(value.getString("id")).toString()==value.getString("id") &&
        value.getString("state") in setOf("draft","issued","void") && Regex("^[0-9a-f]{64}$").matches(value.getString("review_digest")) &&
        value.getInt("currency_precision")==2 && value.getString("rounding")=="half_up_minor_unit" &&
        terms.getString("kind")=="internal_invoice" && terms.getInt("amount_due_minor")==0 &&
        terms.getString("currency") in setOf("USD","EUR","GBP","INR") && value.getJSONObject("totals").getString("amount_due_minor")=="0")
    billingRows(value.getJSONArray("adjustments"),32);billingRows(value.getJSONArray("history"),67)
}
private fun billingReport(value:JSONObject,workspace:String,actor:String,change:BillingPending?){
    require(value.getString("workspace_id")==workspace && value.getString("actor_id")==actor && !value.getBoolean("payments_enabled") &&
        value.getInt("revision")>=0 && value.getInt("invoice_limit")==10 && value.getInt("history_limit")==50 &&
        value.getInt("adjustment_limit")==32 && value.getString("max_adjustment_minor")=="10000000000000" &&
        value.getString("rounding")=="half_up_minor_unit")
    val precision=value.getJSONObject("currency_precision")
    require(precision.length()==4 && listOf("USD","EUR","GBP","INR").all{precision.getInt(it)==2})
    val invoices=billingRows(value.getJSONArray("invoices"),10);invoices.forEach{billingInvoice(it,workspace)}
    value.optJSONObject("selected_invoice")?.let{billingInvoice(it,workspace)}
    val history=billingRows(value.getJSONArray("history"),50);billingRows(value.getJSONArray("plans"),500)
    billingRows(value.getJSONArray("periods"),120);billingRows(value.getJSONArray("actions"),1024)
    if(!value.isNull("next_invoice_id"))require(invoices.size==10 && invoices.last().getString("id")==value.getString("next_invoice_id"))
    if(!value.isNull("next_history_revision"))require(history.size==50 && history.last().getInt("revision")==value.getInt("next_history_revision"))
    if(change==null)require(value.isNull("command_receipt")) else{
        val receipt=value.getJSONObject("command_receipt")
        require(receipt.getString("id")==change.id && receipt.getString("actor")==actor && receipt.getString("action")==change.action &&
            receipt.getInt("revision")>change.revision && receipt.getInt("revision")<=value.getInt("revision") &&
            billingNullable(receipt,"invoice_id")==(if(change.action=="draft")change.id else change.invoice) &&
            billingNullable(receipt,"reviewed_digest")==change.digest && Regex("^[0-9a-f]{64}$").matches(receipt.getString("request_digest")) &&
            receipt.get("reused") is Boolean)
    }
}

@Composable
fun BillingPanel(api:NativeApi,workspace:String){
    WorkspaceEntitlements(api,workspace)
    val scope=rememberCoroutineScope()
    val resolver=LocalContext.current.contentResolver
    val owner=remember(api,workspace){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var report by remember(owner){mutableStateOf<JSONObject?>(null)}
    var choice by remember(owner){mutableStateOf<JSONObject?>(null)}
    var taxLabel by remember(owner){mutableStateOf("")}
    var tax by remember(owner){mutableStateOf("")}
    var rate by remember(owner){mutableStateOf("")}
    var jurisdiction by remember(owner){mutableStateOf("")}
    var reference by remember(owner){mutableStateOf("")}
    var note by remember(owner){mutableStateOf("")}
    var amount by remember(owner){mutableStateOf("")}
    var reason by remember(owner){mutableStateOf("")}
    var treatment by remember(owner){mutableStateOf("taxable")}
    var lookup by remember(owner){mutableStateOf("")}
    var busy by remember(owner){mutableStateOf(false)}
    var expanded by remember(owner){mutableStateOf(false)}
    var details by remember(owner){mutableStateOf(false)}
    var selectedDetails by remember(owner){mutableStateOf(false)}
    var notice by remember(owner){mutableStateOf("")}
    var pending by remember(owner){mutableStateOf<BillingPending?>(null)}
    var confirmed by remember(owner){mutableStateOf(false)}
    var prepared by remember(owner){mutableStateOf<BillingExport?>(null)}
    var pendingExport by remember(owner){mutableStateOf<BillingExport?>(null)}
    var activeRequest by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{activeRequest?.cancel();prepared=null;pendingExport=null;pending=null}}
    fun edited(){pending=null;confirmed=false}
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")){uri->
        val artifact=pendingExport;pendingExport=null
        if(uri==null || artifact==null){if(currentOwner===owner)busy=false}
        else activeRequest=scope.launch{
            try{
                require(api.approvalIdentity()==artifact.actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                withContext(Dispatchers.IO){requireNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(artifact.bytes)}}
                if(currentOwner===owner)notice="Verified private invoice exported."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner)notice="Private export was cancelled or unavailable."}
            finally{if(currentOwner===owner)busy=false}
        }
    }
    fun load(body:JSONObject=JSONObject(),review:BillingPending?=null){
        if(busy || review!=null && !confirmed)return
        busy=true;prepared=null;pending=null;confirmed=false;choice=null
        notice="Reading the authoritative billing ledger…"
        val request=JSONObject(body.toString())
        activeRequest=scope.launch{
            try{
                val actor=api.approvalIdentity()
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(review==null || review.actor==actor)
                val result=JSONObject(api.templateCommand(workspace,actor,"billing",request))
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==actor)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                billingReport(result,workspace,actor,review)
                if(request.has("invoice_id"))require(result.getJSONObject("selected_invoice").getString("id")==request.getString("invoice_id"))
                if(request.has("before_history_revision"))require(billingRows(result.getJSONArray("history"),50).all{
                    it.getInt("revision")<request.getInt("before_history_revision")})
                if(request.optString("export")=="json"){
                    val artifact=result.getJSONObject("export");val selected=result.getJSONObject("selected_invoice")
                    require(artifact.getString("workspace_id")==workspace && artifact.getString("invoice_id")==selected.getString("id") &&
                        artifact.getString("review_digest")==selected.getString("review_digest") && artifact.getString("mime")=="application/json" &&
                        artifact.getString("filename")=="thinkframe-internal-invoice-"+selected.getString("id")+".json" &&
                        artifact.getString("data").length<=174764)
                    val bytes=Base64.decode(artifact.getString("data"),Base64.NO_WRAP)
                    val digest=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it)}
                    require(bytes.size in 1..131072 && bytes.size==artifact.getInt("bytes") && digest==artifact.getString("sha256") &&
                        Base64.encodeToString(bytes,Base64.NO_WRAP)==artifact.getString("data"))
                    val document=JSONObject(bytes.toString(Charsets.UTF_8));val retained=document.getJSONObject("invoice")
                    require(document.getString("schema")=="thinkframe.internal-invoice-export.v1" && !document.getBoolean("payments_enabled") &&
                        document.getString("amount_due_minor")=="0" && retained.getString("workspace_id")==workspace &&
                        retained.getString("id")==selected.getString("id") && retained.getString("review_digest")==selected.getString("review_digest"))
                    prepared=BillingExport(actor,artifact.getString("filename"),bytes)
                }else require(result.isNull("export"))
                report=result;selectedDetails=result.optJSONObject("selected_invoice")!=null
                notice=if(review!=null)"Exact internal decision confirmed. Current invoice state and history refreshed."
                    else if(prepared!=null)"Private invoice export integrity verified." else "Current internal records loaded."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){
                report=null;prepared=null;notice="Record or decision unconfirmed. Read current history before preparing another change. No retry was sent."
            }}
            finally{if(currentOwner===owner)busy=false}
        }
    }
    fun prepare(offer:JSONObject,current:JSONObject){
        try{
            val change=JSONObject(offer.getJSONObject("change").toString())
            val id=UUID.randomUUID().toString();val revision=current.getInt("revision")
            change.put("id",id).put("revision",revision).put("consent",true)
            when(change.getString("action")){
                "subscribe"->{
                    require(tax.toInt().toString()==tax && rate.toInt().toString()==rate)
                    change.put("tax_label",taxLabel.trim()).put("tax_bps",tax.toInt()).put("rate_minor",rate.toInt())
                    val info=JSONObject()
                    listOf("jurisdiction" to jurisdiction,"reference" to reference,"note" to note).forEach{(key,value)->
                        if(value.trim().isNotEmpty())info.put(key,value.trim())
                    }
                    if(info.length()>0)change.put("tax_information",info)
                }
                "adjust"->change.put("amount_minor",amount.trim()).put("tax_treatment",treatment)
            }
            if(change.getString("action") in setOf("adjust","reverse_adjustment"))change.put("reason",reason.trim())
            pending=BillingPending(current.getString("actor_id"),id,revision,change.getString("action"),offer.getString("label"),
                change.optString("invoice_id").takeIf{it.isNotEmpty()},change.optString("expected_digest").takeIf{it.isNotEmpty()},change.toString())
            confirmed=false;notice="Review the exact command and current invoice before confirming."
        }catch(_:Exception){pending=null;confirmed=false;notice="Enter exact integer terms before preparing review."}
    }
    Column(verticalArrangement=Arrangement.spacedBy(8.dp)){
        Text("Internal invoices and adjustments",style=MaterialTheme.typography.titleMedium)
        Text("Internal allocation records. No payment is due. Prices, rates and tax information are supplied by the workspace owner.")
        TextButton({load()},enabled=!busy){Text("Refresh latest invoices")}
        OutlinedTextField(lookup,{lookup=it},label={Text("Retained invoice ID")},enabled=!busy)
        TextButton({
            try{val id=UUID.fromString(lookup).toString();load(JSONObject().put("invoice_id",id))}
            catch(_:Exception){notice="Enter a complete invoice ID."}
        },enabled=!busy){Text("Read retained invoice")}
        Text(notice)
        report?.let{current->
            Text("Shared revision "+current.getInt("revision")+" · "+current.getInt("members")+" active members · "+current.getInt("invoice_count")+" retained invoices")
            Text(if(current.getBoolean("entitled"))"Internal invoicing enabled" else "Internal invoicing inactive")
            billingRows(current.getJSONArray("invoices"),10).forEach{invoice->
                val terms=invoice.getJSONObject("snapshot")
                Text(terms.getString("month")+" · "+invoice.getString("state")+" · "+invoice.getJSONObject("totals").getString("total_minor")+" "+terms.getString("currency")+" minor units")
                Text("Two decimal places; integer half-up rounding.")
                SelectionContainer{Text(invoice.getString("id"))}
                TextButton({load(JSONObject().put("invoice_id",invoice.getString("id")))},enabled=!busy){Text("Review invoice and adjustment history")}
            }
            if(!current.isNull("next_invoice_id"))TextButton({
                load(JSONObject().put("before_invoice_id",current.getString("next_invoice_id")))
            },enabled=!busy){Text("Read older invoice page")}
            current.optJSONObject("selected_invoice")?.let{selected->
                TextButton({selectedDetails=!selectedDetails},enabled=!busy){Text("Selected immutable invoice, totals and audit history")}
                if(selectedDetails)SelectionContainer{Text(selected.toString(2))}
                if(!selected.getBoolean("history_complete"))Text("This legacy invoice predates exact lifecycle review receipts. Missing evidence is not reconstructed.")
                TextButton({load(JSONObject().put("invoice_id",selected.getString("id")).put("export","json"))},enabled=!busy){Text("Prepare private JSON export")}
            }
            prepared?.let{artifact->
                TextButton({
                    pendingExport=artifact;busy=true;save.launch(artifact.name)
                },enabled=!busy){Text("Save verified "+artifact.name)}
            }
            TextButton({details=!details},enabled=!busy){Text("Owner terms and shared billing history page")}
            if(details)SelectionContainer{Text(JSONObject(current.toString()).apply{remove("actions");remove("export")}.toString(2))}
            Text(if(current.getBoolean("history_complete"))"All shared ledger events are displayed."
                else "Showing "+current.getJSONArray("history").length()+" of "+current.getInt("history_count")+" shared ledger events. Select an invoice for its own retained history.")
            if(!current.isNull("next_history_revision"))TextButton({
                load(JSONObject().put("before_history_revision",current.getInt("next_history_revision")))
            },enabled=!busy){Text("Read older administrative events")}
            if(current.getBoolean("can_edit")){
                TextButton({expanded=true},enabled=!busy){Text("Choose an internal decision")}
                DropdownMenu(expanded=expanded,onDismissRequest={expanded=false}){
                    billingRows(current.getJSONArray("actions"),1024).forEach{offer->
                        DropdownMenuItem(text={Text(offer.getString("label"))},onClick={
                            choice=offer;expanded=false;edited();taxLabel="";tax="";rate="";jurisdiction="";reference="";note="";amount="";reason="";treatment="taxable"
                        })
                    }
                }
                choice?.let{offer->
                    val action=offer.getJSONObject("change").getString("action")
                    Text(offer.getString("label"))
                    if(action=="subscribe"){
                        OutlinedTextField(taxLabel,{taxLabel=it;edited()},label={Text("Owner tax label")},enabled=!busy)
                        OutlinedTextField(tax,{tax=it;edited()},label={Text("Tax basis points")},enabled=!busy)
                        OutlinedTextField(rate,{rate=it;edited()},label={Text("Minor units per million verified tokens")},enabled=!busy)
                        OutlinedTextField(jurisdiction,{jurisdiction=it;edited()},label={Text("Owner-supplied jurisdiction (optional)")},enabled=!busy)
                        OutlinedTextField(reference,{reference=it;edited()},label={Text("Owner-supplied tax reference (optional)")},enabled=!busy)
                        OutlinedTextField(note,{note=it;edited()},label={Text("Owner tax note (optional)")},enabled=!busy)
                    }
                    if(action=="adjust"){
                        OutlinedTextField(amount,{amount=it;edited()},label={Text("Signed adjustment in integer minor units")},enabled=!busy)
                        Row{
                            RadioButton(selected=treatment=="taxable",onClick={treatment="taxable";edited()},enabled=!busy);Text("Taxable")
                            RadioButton(selected=treatment=="non_taxable",onClick={treatment="non_taxable";edited()},enabled=!busy);Text("Non-taxable")
                        }
                    }
                    if(action in setOf("adjust","reverse_adjustment"))OutlinedTextField(reason,{reason=it;edited()},label={Text("Reason retained in immutable history")},enabled=!busy)
                    Button({prepare(offer,current)},enabled=!busy){Text("Prepare exact owner review")}
                }
                pending?.let{review->
                    Text(review.label)
                    Text("Actor "+review.actor+" · Workspace "+workspace+" · Shared revision "+review.revision)
                    review.digest?.let{SelectionContainer{Text("Reviewed invoice digest "+it)}}
                    SelectionContainer{Text(JSONObject(review.command).toString(2))}
                    Row{Checkbox(checked=confirmed,onCheckedChange={confirmed=it},enabled=!busy);Text("Confirm this exact internal decision")}
                    Button({load(JSONObject().put("change",JSONObject(review.command)),review)},enabled=!busy && confirmed){Text("Record reviewed decision")}
                }
            }else Text("Read only. Owner authorization and both write gates are required for changes.")
        }
    }
}

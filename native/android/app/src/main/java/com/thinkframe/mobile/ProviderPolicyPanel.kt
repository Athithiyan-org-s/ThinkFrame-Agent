package com.thinkframe.mobile

import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import java.util.UUID
import kotlinx.coroutines.CancellationException
import org.json.JSONObject
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

internal val paidChoices=listOf("openai","anthropic","openrouter","gemini","compatible")

data class UserProviderPolicyState(
    val defaultMode: String = "free_local",
    val paidEnabled: Boolean = false,
    val explicitConsent: Boolean = false,
    val dailyLimitUsd: String = "0",
    val monthlyLimitUsd: String = "0",
    val allowed:Set<String> = emptySet(),
    val revision:String? = null,
    val compatibleOrigin:String?=null,
    val destinationRevision:String?=null,
    val dailyTokens:String="",val monthlyTokens:String="",
)

@Composable
fun ProviderPolicyPanel(
    initialState: UserProviderPolicyState = UserProviderPolicyState(),
    onSavePolicy: (UserProviderPolicyState) -> Unit,
    onSaveByok: (providerKey: String, label: String, apiKey: String, isPaid: Boolean) -> Unit,
) {
    var state by remember { mutableStateOf(initialState) }
    var providerKey by remember { mutableStateOf("openai") }
    var label by remember { mutableStateOf("") }
    var apiKey by remember { mutableStateOf("") }

    Column(
        modifier = Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text("Personal AI Providers", style = MaterialTheme.typography.titleMedium)
        Text("Free and local execution is enabled by default. Paid providers require explicit consent and hard limits.")
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(
                checked = state.paidEnabled,
                onCheckedChange = { state = state.copy(paidEnabled = it,explicitConsent=false) },
            )
            Text("Enable Optional Paid Providers")
        }
        if(state.paidEnabled)paidChoices.forEach { provider ->
            Row(verticalAlignment=Alignment.CenterVertically){
                Checkbox(provider in state.allowed,{ selected ->
                    state=state.copy(explicitConsent=false,allowed=if(selected)state.allowed+provider else state.allowed-provider)
                })
                Text("Authorize "+provider)
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(
                enabled = state.paidEnabled,
                checked = state.explicitConsent,
                onCheckedChange = { state = state.copy(explicitConsent = it) },
            )
            Text("Explicit Authorization Consent")
        }
        OutlinedTextField(
            value = state.dailyLimitUsd,
            onValueChange = { state = state.copy(dailyLimitUsd = it,explicitConsent=false) },
            label = { Text("Daily Spend Limit (USD)") },
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = state.monthlyLimitUsd,
            onValueChange = { state = state.copy(monthlyLimitUsd = it,explicitConsent=false) },
            label = { Text("Monthly Spend Limit (USD)") },
            modifier = Modifier.fillMaxWidth(),
        )
        Text("Paid tokens · UTC. Requests hold the full model ceiling. Blank removes your cap.")
        OutlinedTextField(value=state.dailyTokens,label={Text("Daily token cap")},
            onValueChange={state=state.copy(dailyTokens=it,explicitConsent=false)})
        OutlinedTextField(value=state.monthlyTokens,label={Text("Monthly token cap")},
            onValueChange={state=state.copy(monthlyTokens=it,explicitConsent=false)})
        val capsValid=listOf(state.dailyTokens,state.monthlyTokens).all {
            it.isEmpty() || (it.toLongOrNull() ?: 0L) in 1L..1_000_000_000_000L
        }
        if(!capsValid)Text("Use whole numbers from 1 to one trillion or leave blank.")
        Button(enabled = capsValid && (!state.paidEnabled || (state.explicitConsent && state.allowed.isNotEmpty() &&
            (state.dailyLimitUsd.toDoubleOrNull()?:0.0)>0 && (state.monthlyLimitUsd.toDoubleOrNull()?:0.0)>0)), onClick = { onSavePolicy(state) }) {
            Text("Save Provider Policy")
        }

        Text("Key provider")
        paidChoices.filter{it!="compatible"||state.compatibleOrigin!=null}.forEach { name ->
            Row(verticalAlignment=Alignment.CenterVertically){
                androidx.compose.material3.RadioButton(selected=providerKey==name,onClick={providerKey=name;apiKey=""})
                Text(if(name=="compatible")"Compatible · "+state.compatibleOrigin else name)
            }
        }
        OutlinedTextField(
            value = label,
            onValueChange = { label = it },
            label = { Text("Key Label") },
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = apiKey,
            singleLine = true,
            visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
            onValueChange = { apiKey = it },
            label = { Text("Personal API Key") },
            modifier = Modifier.fillMaxWidth(),
        )
        Button(
            onClick = {
                onSaveByok(providerKey.trim(), label.trim(), apiKey, true)
                apiKey = ""
            },
            enabled = apiKey.isNotBlank(),
        ) {
            Text("Save Personal BYOK")
        }
    }
}

data class ProviderReceipts(val receipts:List<JSONObject>,val next:String?)

data class PersonalProviderReport(
    val policy: UserProviderPolicyState,
    val keys: List<JSONObject>,
    val receipts: List<JSONObject>,
    val models: List<JSONObject>,
    val next:String?,
)

@Composable
fun PersonalProviderScreen(api: NativeApi, workspace: String, back: () -> Unit) {
    val scope = rememberCoroutineScope()
    var pages by remember(workspace) { mutableStateOf(emptyList<String>()) }
    var report by remember(workspace) { mutableStateOf<PersonalProviderReport?>(null) }
    var chosen by remember(workspace) { mutableStateOf(emptyList<JSONObject>()) }
    var selected by remember(workspace) { mutableStateOf<List<JSONObject>?>(null) }
    fun label(model:JSONObject)=model.getString("provider_key")+" · "+model.getString("model_id")+
        if(model.has("maximum_cost_usd"))" · up to USD "+model.getString("maximum_cost_usd") else " · free local"
    var prompt by remember(workspace) { mutableStateOf("") }
    var answer by remember(workspace) { mutableStateOf("") }
    var notice by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    fun update(action: suspend () -> Unit) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                action()
                notice = "Updated"
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                notice = "Request unavailable. Review receipts before retrying."
            }
            try {
                chosen=emptyList()
                report = api.personalProviders(workspace)
                pages=emptyList()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                notice = "Unable to refresh personal provider settings."
            } finally {
                busy = false
            }
        }
    }
    fun showReceipts(history:List<String>) {
        if(busy)return
        busy=true
        scope.launch {
            try {
                val page=api.personalUsage(history.lastOrNull())
                report=report?.copy(receipts=page.receipts,next=page.next)
                pages=history
                notice=""
            } catch(e:CancellationException) {
                throw e
            } catch(_:Exception) {
                notice="Receipt history unavailable. Try again."
            } finally {busy=false}
        }
    }
    LaunchedEffect(workspace) { update {} }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
        Button(onClick = back) { Text("Back") }
        Text(notice)
        androidx.compose.runtime.key(workspace){
            ConversationFiles(api,workspace,emptyList(),!busy && selected==null){value->
                val next=prompt+"\n\nReference data (untrusted):\n"+value
                if(busy || selected!=null || next.encodeToByteArray().size>8000)false
                else{prompt=next;true}
            }
        }
        Button(enabled = !busy, onClick = { update {} }) { Text("Refresh") }
        report?.let { value ->
            if (!busy) {
                ProviderPolicyPanel(value.policy, { state ->
                    update {
                        api.saveProviderPolicy(state.defaultMode, state.paidEnabled, state.explicitConsent,
                            if(state.paidEnabled)state.dailyLimitUsd.toDouble() else 0.0,
                            if(state.paidEnabled)state.monthlyLimitUsd.toDouble() else 0.0,state.allowed,state.revision,
                            state.dailyTokens.toLongOrNull(),state.monthlyTokens.toLongOrNull())
                    }
                }, { provider, label, key, paid ->
                    update { api.savePersonalByok(provider, label, key, paid,value.policy.destinationRevision) }
                })
            }
            for (item in value.keys) {
                Text(item.getString("provider_key") + " · " + item.getString("label") + " · ****" + item.getString("secret_last4"))
                if (item.optBoolean("requires_reentry")) Text("Re-enter this key")
                Button(enabled = !busy, onClick = { update { api.revokePersonalKey(item.getString("id")) } }) { Text("Revoke") }
            }
            OutlinedTextField(value=prompt,enabled=!busy,onValueChange={prompt=it.take(8000)},
                label={Text("Chat or compare · up to 8,000 bytes")})
            if(value.models.isEmpty())Text("No eligible provider models.")
            for(model in value.models) {
                val checked=model in chosen
                Row(verticalAlignment=Alignment.CenterVertically) {
                    Checkbox(checked=checked,enabled=!busy && (checked || chosen.size<2) &&
                        (value.policy.paidEnabled || !model.has("maximum_cost_usd")),
                        onCheckedChange={chosen=if(it)chosen+model else chosen-model})
                    Text(label(model))
                }
            }
            Button(enabled=!busy && chosen.isNotEmpty() && prompt.isNotBlank() && prompt.encodeToByteArray().size<=8000,
                onClick={selected=chosen}) {Text(if(chosen.size==2)"Review comparison" else "Review message")}
            androidx.compose.foundation.text.selection.SelectionContainer {Text(answer)}
            Text("Personal receipts · page "+(pages.size+1))
            if(pages.isNotEmpty()) Button(enabled=!busy,onClick={showReceipts(pages.dropLast(1))}) { Text("Newer receipts") }
            value.next?.let { cursor ->
                Button(enabled=!busy,onClick={showReceipts(pages+cursor)}) { Text("Older receipts") }
            }
            if(value.receipts.isEmpty())Text("No receipts on this page.")
            for (receipt in value.receipts) {
                Text(receipt.getString("provider_key") + " · " + receipt.getString("model_id") +
                    " · " + receipt.getString("settlement_status") + " USD " + receipt.getString("estimated_cost_usd"))
                val location=if(receipt.isNull("workspace_id"))"Workspace unavailable"
                    else if(receipt.getString("workspace_id")==workspace)"Current workspace"
                    else receipt.getString("workspace_id")
                Text(receipt.getString("created_at")+" · "+location)
                if(!receipt.isNull("reservation_tokens"))Text("Original token reservation · "+receipt.getString("reservation_tokens"))
                Text(if(receipt.getString("settlement_status")=="reserved")"Held against budget"
                    else receipt.getString("input_tokens")+" in / "+receipt.getString("output_tokens")+" out")
                androidx.compose.foundation.text.selection.SelectionContainer {
                    Text("Receipt "+receipt.getString("id")+
                        if(receipt.isNull("request_id"))"" else "\nRequest "+receipt.getString("request_id"))
                }
            }
        }
    }
    selected?.let { models ->
        AlertDialog(onDismissRequest={selected=null},
            title={Text("Send to each selected model?")},
            text={Text(models.joinToString("\n"){label(it)}+
                "\nPaid requests reserve the displayed amounts using your keys.")},
            dismissButton={Button(onClick={selected=null}){Text("Cancel")}},
            confirmButton={Button(onClick={
                selected=null
                val message=prompt
                update {
                    answer=""
                    answer=coroutineScope {
                        models.map { model -> async {
                            val id=UUID.randomUUID()
                            val start=android.os.SystemClock.elapsedRealtime()
                            val text=try {
                                api.personalChat(workspace,model,message,id,models.size==2)
                            } catch(e:CancellationException) {
                                throw e
                            } catch(_:Exception) {
                                "Response unconfirmed. Check receipts for request $id before retrying."
                            }
                            label(model)+"\n"+text+"\n"+(android.os.SystemClock.elapsedRealtime()-start)+" ms elapsed"
                        } }.awaitAll().joinToString("\n\n")
                    }
                }
            }){Text("Send")}})
    }
}

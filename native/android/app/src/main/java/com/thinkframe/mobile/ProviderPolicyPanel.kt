package com.thinkframe.mobile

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

data class UserProviderPolicyState(
    val defaultMode: String = "free_local",
    val paidEnabled: Boolean = false,
    val explicitConsent: Boolean = false,
    val dailyLimitUsd: String = "0",
    val monthlyLimitUsd: String = "0",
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
                onCheckedChange = { state = state.copy(paidEnabled = it) },
            )
            Text("Enable Optional Paid Providers")
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(
                checked = state.explicitConsent,
                onCheckedChange = { state = state.copy(explicitConsent = it) },
            )
            Text("Explicit Authorization Consent")
        }
        OutlinedTextField(
            value = state.dailyLimitUsd,
            onValueChange = { state = state.copy(dailyLimitUsd = it) },
            label = { Text("Daily Spend Limit (USD)") },
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = state.monthlyLimitUsd,
            onValueChange = { state = state.copy(monthlyLimitUsd = it) },
            label = { Text("Monthly Spend Limit (USD)") },
            modifier = Modifier.fillMaxWidth(),
        )
        Button(onClick = { onSavePolicy(state) }) {
            Text("Save Provider Policy")
        }

        OutlinedTextField(
            value = providerKey,
            onValueChange = { providerKey = it },
            label = { Text("BYOK Provider (openai, anthropic, gemini, openrouter)") },
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = label,
            onValueChange = { label = it },
            label = { Text("Key Label") },
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = apiKey,
            onValueChange = { apiKey = it },
            label = { Text("Personal API Key") },
            modifier = Modifier.fillMaxWidth(),
        )
        Button(
            onClick = {
                onSaveByok(providerKey.trim(), label.trim(), apiKey, state.paidEnabled)
                apiKey = ""
            },
            enabled = apiKey.isNotBlank(),
        ) {
            Text("Save Personal BYOK")
        }
    }
}

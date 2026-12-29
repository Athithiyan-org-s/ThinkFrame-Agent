import SwiftUI

struct UserProviderPolicyState {
    var defaultMode: String = "free_local"
    var paidEnabled: Bool = false
    var explicitConsent: Bool = false
    var dailyLimitUsd: String = "0"
    var monthlyLimitUsd: String = "0"
}

struct ProviderPolicyView: View {
    @State private var policy = UserProviderPolicyState()
    @State private var providerKey: String = "openai"
    @State private var keyLabel: String = ""
    @State private var apiKey: String = ""

    let onSavePolicy: (UserProviderPolicyState) -> Void
    let onSaveByok: (_ providerKey: String, _ label: String, _ apiKey: String, _ isPaid: Bool) -> Void

    var body: some View {
        Form {
            Section("Personal AI Providers") {
                Text("Free and local execution is enabled by default. Paid providers require explicit consent and hard limits.")
                    .font(.footnote)
                Toggle("Enable Optional Paid Providers", isOn: $policy.paidEnabled)
                Toggle("Explicit Authorization Consent", isOn: $policy.explicitConsent)
                TextField("Daily Spend Limit (USD)", text: $policy.dailyLimitUsd)
                TextField("Monthly Spend Limit (USD)", text: $policy.monthlyLimitUsd)
                Button("Save Provider Policy") {
                    onSavePolicy(policy)
                }
            }

            Section("Personal BYOK") {
                TextField("Provider (openai, anthropic, gemini, openrouter)", text: $providerKey)
                TextField("Key Label", text: $keyLabel)
                SecureField("API Key", text: $apiKey)
                Button("Save Personal BYOK") {
                    onSaveByok(providerKey, keyLabel, apiKey, policy.paidEnabled)
                    apiKey = ""
                }
                .disabled(apiKey.isEmpty)
            }
        }
    }
}

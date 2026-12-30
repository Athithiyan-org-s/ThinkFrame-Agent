import SwiftUI

struct PersonalProviders: Sendable {
    struct Model: Decodable, Identifiable, Sendable {
        let provider_key, model_id: String
        let maximum_cost_usd: Double?
        let max_output_tokens: Int?
        var id: String { provider_key + "/" + model_id }
        var label:String { id + (maximum_cost_usd.map { " · up to USD "+String($0) } ?? " · free local") }
    }
    struct Key: Decodable, Identifiable, Sendable {
        let id: UUID
        let provider_key, label, secret_last4: String
        let requires_reentry: Bool
    }
    struct Receipt: Decodable, Identifiable, Sendable {
        let id: UUID
        let provider_key, model_id, settlement_status: String
        let created_at:String
        let workspace_id, request_id:UUID?
        let reservation_tokens:Int?
        let input_tokens,output_tokens:Int
        let estimated_cost_usd: Double
    }
    struct Destination:Decodable,Sendable { let origin,revision:String }
    struct Policy: Decodable, Sendable {
        let compatible_destination:Destination?
        let default_mode: String
        let paid_enabled: Bool
        let allowed_providers: [String]?
        let updated_at: String?
        let daily_token_limit,monthly_token_limit:Int?
        let daily_spend_limit_usd, monthly_spend_limit_usd: Double?
    }
    struct Models: Decodable { let models: [Model] }
    struct Usage: Decodable, Sendable { let receipts: [Receipt]; let next: UUID? }
    struct Keys: Decodable { let credentials: [Key] }
    struct Settings: Decodable { let policy: Policy }
    let settings: Policy
    let keys: [Key]
    var usage: Usage
    let models: [Model]
}

struct ProviderPolicyView: View {
    let api: NativeAPI
    let workspace: UUID
    @State private var pages:[UUID] = []
    @State private var report: PersonalProviders?
    private let choices = ["openai","anthropic","gemini","openrouter","compatible"]
    @State private var allowed = Set<String>()
    @State private var paid = false
    @State private var consent = false
    @State private var dailyTokens=""
    @State private var monthlyTokens=""
    private var validCaps:Bool {
        [dailyTokens,monthlyTokens].allSatisfy { value in
            value.isEmpty || (1...1_000_000_000_000).contains(Int(value) ?? 0)
        }
    }
    @State private var daily = "0"
    @State private var monthly = "0"
    @State private var provider = "openai"
    @State private var label = ""
    @State private var key = ""
    @State private var prompt = ""
    @State private var answer = ""
    @State private var notice = ""
    @State private var busy = false
    struct Review:Identifiable,Sendable {
        let id=UUID()
        let models:[PersonalProviders.Model]
        let message:String
    }
    @State private var chosen=Set<String>()
    @State private var selection:Review?

    private func send(_ review:Review) {
        let service=api
        let scope=workspace
        run {
            answer=""
            let results=await withTaskGroup(of:(Int,String).self,returning:[String].self) { group in
                for (index,model) in review.models.enumerated() {
                    group.addTask {
                        let id=UUID()
                        let start=ProcessInfo.processInfo.systemUptime
                        let reply:String
                        do {
                            reply=try await service.personalChat(model,workspace:scope,prompt:review.message,requestID:id,comparison:review.models.count==2)
                        } catch {
                            reply="Response unconfirmed. Check receipts for request "+id.uuidString+" before retrying."
                        }
                        let elapsed=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
                        return (index,model.label+"\n"+reply+"\n"+String(elapsed)+" ms elapsed")
                    }
                }
                var ordered=Array(repeating:"",count:review.models.count)
                for await (index,text) in group { ordered[index]=text }
                return ordered
            }
            answer=results.joined(separator:"\n\n")
        }
    }

    @MainActor private func receipts(_ history:[UUID]) {
        guard !busy else {return}
        busy=true
        Task {
            defer {busy=false}
            do {
                let page=try await api.personalUsage(before:history.last)
                report?.usage=page
                pages=history
                notice=""
            } catch {notice="Receipt history unavailable. Try again."}
        }
    }

    @MainActor private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                notice = "Updated"
            } catch {
                notice = "Request unavailable. Review receipts before retrying."
            }
            do {
                let value = try await api.personalProviders(workspace:workspace)
                chosen.removeAll()
                pages=[]
                report = value
                paid = value.settings.paid_enabled
                allowed = Set(value.settings.allowed_providers ?? []).intersection(choices)
                dailyTokens=value.settings.daily_token_limit.map { String($0) } ?? ""
                monthlyTokens=value.settings.monthly_token_limit.map { String($0) } ?? ""
                daily = String(value.settings.daily_spend_limit_usd ?? 0)
                monthly = String(value.settings.monthly_spend_limit_usd ?? 0)
                consent = false
            } catch { notice = "Unable to refresh personal provider settings." }
        }
    }

    var body: some View {
        Form {
            Section("Personal AI providers") {
                Text(notice)
                Button("Refresh") { run {} }
                Toggle("Enable optional paid providers", isOn: $paid)
                if paid {
                    ForEach(choices,id: \.self) { name in
                        Toggle("Authorize " + name,isOn:Binding(get:{ allowed.contains(name) },set:{ checked in
                            if checked { allowed.insert(name) } else { allowed.remove(name) }
                            consent = false
                        }))
                    }
                    Toggle("I authorize paid requests within these limits", isOn: $consent)
                }
                TextField("Daily USD limit", text: $daily)
                TextField("Monthly USD limit", text: $monthly)
                Text("Paid tokens · UTC. Each request holds the full model ceiling. Blank removes the personal cap.")
                TextField("Daily token cap",text:$dailyTokens).onChange(of:dailyTokens){ _,_ in consent=false }
                TextField("Monthly token cap",text:$monthlyTokens).onChange(of:monthlyTokens){ _,_ in consent=false }
                if !validCaps { Text("Use whole numbers from 1 to one trillion or leave blank.") }
                Button("Save policy") {
                    run {
                        try await api.saveProviderPolicy(defaultMode: report?.settings.default_mode ?? "free_local",
                            paidEnabled: paid, explicitConsent: consent,
                            allowed: Array(allowed).sorted(), revision: report?.settings.updated_at,
                            dailyLimitUsd: Double(daily) ?? 0, monthlyLimitUsd: Double(monthly) ?? 0,
                            dailyTokens:Int(dailyTokens),monthlyTokens:Int(monthlyTokens))
                    }
                }.disabled(report == nil || !validCaps || (paid && (!consent || allowed.isEmpty ||
                    (Double(daily) ?? 0) <= 0 || (Double(monthly) ?? 0) <= 0)))
                .onChange(of:paid) { _,_ in consent = false }
                .onChange(of:daily) { _,_ in consent = false }
                .onChange(of:monthly) { _,_ in consent = false }
            }
            Section("Personal paid keys") {
                Picker("Provider", selection: $provider) {
                    ForEach(choices.filter { $0 != "compatible" }, id: \.self) { Text($0) }
                    if let target=report?.settings.compatible_destination {
                        Text("Compatible · "+target.origin).tag("compatible")
                    }
                }
                TextField("Key label", text: $label)
                SecureField("API key", text: $key)
                    .onChange(of:provider) { _,_ in key = "" }
                Button("Save key") {
                    run {
                        try await api.savePersonalByok(providerKey: provider, label: label, apiKey: key, isPaid: true,
                            destinationRevision:report?.settings.compatible_destination?.revision)
                        key = ""
                    }
                }.disabled(key.isEmpty || (provider=="compatible" && report?.settings.compatible_destination == nil))
                ForEach(report?.keys ?? []) { item in
                    Text(item.provider_key + " · " + item.label + " · ****" + item.secret_last4)
                    if item.requires_reentry { Text("Re-enter this key") }
                    Button("Revoke", role: .destructive) { run { try await api.revokePersonalKey(item.id) } }
                }
            }
            Section("Chat or compare · choose up to two models") {
                TextField("Message", text: $prompt)
                ConversationFiles(api:api,workspace:workspace,rows:[],append:{ value in
                    let next = prompt + "\n\nReference data (untrusted):\n" + value
                    guard !busy, selection == nil, next.utf8.count <= 8000 else { return false }
                    prompt = next
                    return true
                }).id(workspace)
                let models=report?.models ?? []
                if models.isEmpty {Text("No eligible provider models.")}
                ForEach(models) { model in
                    Toggle(model.label,isOn:Binding(get:{chosen.contains(model.id)},set:{ enabled in
                        if enabled {chosen.insert(model.id)} else {chosen.remove(model.id)}
                    }))
                    .disabled(!chosen.contains(model.id) && (chosen.count>=2 || (model.maximum_cost_usd != nil && !paid)))
                }
                let targets=models.filter{chosen.contains($0.id)}
                Button(targets.count==2 ? "Review comparison" : "Review message") {
                    selection=Review(models:targets,message:prompt)
                }.disabled(targets.isEmpty || targets.count>2 || prompt.utf8.count>8000 ||
                           prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                           (!paid && targets.contains{$0.maximum_cost_usd != nil}))
                Text(answer).textSelection(.enabled)
            }
            Section("Personal receipts · page "+String(pages.count+1)) {
                if !pages.isEmpty { Button("Newer receipts"){receipts(Array(pages.dropLast()))} }
                if let next=report?.usage.next { Button("Older receipts"){receipts(pages+[next])} }
                if report?.usage.receipts.isEmpty == true { Text("No receipts on this page.") }
                ForEach(report?.usage.receipts ?? []) { item in
                    DisclosureGroup("\(item.provider_key) · \(item.model_id) · \(item.settlement_status) $\(item.estimated_cost_usd)") {
                        Text(item.created_at)
                        Text(item.workspace_id == workspace ? "Current workspace" : (item.workspace_id?.uuidString ?? "Workspace unavailable"))
                        if item.settlement_status=="reserved" {Text("Held against budget")}
                        else {Text("\(item.input_tokens) in / \(item.output_tokens) out")}
                        if let reserved=item.reservation_tokens { Text("Original token reservation · "+String(reserved)) }
                        Text("Receipt "+item.id.uuidString).textSelection(.enabled)
                        if let request=item.request_id {Text("Request "+request.uuidString).textSelection(.enabled)}
                    }
                }
            }
        }
        .disabled(busy)
        .onAppear { run {} }
        .alert(item: $selection) { review in
            Alert(title:Text("Send to each selected model?"),
                  message:Text(review.models.map{$0.label}.joined(separator:"\n") +
                    "\nPaid requests reserve the displayed amounts using your keys."),
                  primaryButton:.default(Text("Send")){send(review)},secondaryButton:.cancel())
        }
    }
}

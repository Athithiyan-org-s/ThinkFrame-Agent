import SwiftUI
import UniformTypeIdentifiers

struct GeminiView: View {
    @Environment(\.scenePhase) private var scenePhase
    let api: NativeAPI
    let membership: Membership
    @State private var recovery = false
    @State private var localResult: LocalRun?
    @State private var choosingDocument = false
    @State private var excerpt = ""
    @State private var importing = false
    @State private var routePriority="bound"
    @State private var options: [GeminiAlternative] = []
    @State private var routingSource: UUID?
    @State private var unresolvedRoute: UUID?
    @State private var selected: [UUID] = []
    @State private var comparison: [GeminiRun] = []
    @State private var connection: GeminiConnection?
    @State private var history: [GeminiRun] = []
    @State private var key = ""
    @State private var capacity: HostedEffectCapacity?
    @State private var objective: GeminiObjective?
    @State private var retainedObjective: RetainedGeminiObjective?
    @State private var retainedID = ""
    @State private var forgetObjective = false
    @State private var prompt = ""
    @State private var inputCap = ""
    @State private var totalCap = ""
    private var capsEligible:Bool {source == nil && prompt.utf8.count<=2400}
    private var validCaps:Bool {(inputCap.isEmpty && totalCap.isEmpty) || (capsEligible && (inputCap.isEmpty || Int(inputCap).map{(1...3999996).contains($0)} == true) && (totalCap.isEmpty || Int(totalCap).map{(2...4001280).contains($0)} == true))}
    @State private var review: ReviewedChatTurn?
    @State private var consent = false
    @State private var thread: UUID?
    @State private var offset = 0
    @State private var source: UUID?
    @State private var turnAction = "continue"
    @State private var pending: UUID?
    @State private var busy = false
    @State private var available = false
    @State private var notice = ""
    @State private var disconnect = false
    @State private var remove: GeminiRun?
    @State private var streamNotice = ""
    @State private var runAlerts = false
    private var watchedID: UUID? {
        scenePhase == .active && !busy ? history.first(where: { $0.active || $0.answer_state == "accounting_pending" })?.id : nil
    }

    var body: some View {
        Form {
            Section("Your Gemini connection") {
                Text("Your key is sent only to the configured secure server and is never stored on this device. Credential verification alone does not enable inference.").font(.footnote)
                if let connection {
                    Text(connection.state.replacingOccurrences(of: "_", with: " "))
                    Text(connection.model_id ?? "No model")
                    if membership.role != "viewer" {
                        SecureField("Gemini API key", text: $key)
                            .textContentType(.password).textInputAutocapitalization(.never)
                            .autocorrectionDisabled().disabled(busy)
                        Button("Save or replace key") { Task { await saveKey() } }
                            .disabled(busy || !(16...4096).contains(key.utf8.count))
                        if connection.state != "disconnected" {
                            Button("Disconnect key", role: .destructive) { disconnect = true }.disabled(busy)
                        }
                    }
                } else { Text("Connection unavailable. Refresh to load it.") }
                Button("Refresh connection and history") { Task { await reload() } }.disabled(busy)
                if thread != nil {
                    Button("Recent history") { thread = nil; offset = 0; Task { await reload() } }.disabled(busy)
                    Button("Newer turns") { offset -= 10; Task { await reload() } }.disabled(busy || offset == 0)
                    Button("Older turns") { offset += 10; Task { await reload() } }.disabled(busy || offset >= 90 || history.count < 10)
                }
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote) }
                if !streamNotice.isEmpty { Text(streamNotice).font(.caption) }
                RunNotificationControl(enabled:$runAlerts)
            }
            if available && membership.role != "viewer" {
                PrivateContext(api:api,workspace:membership.id) { id,adaptive in
                    thread=nil;offset=0;objective=nil
                    Task {
                        await reload()
                        if adaptive { await openObjective(id) }
                    }
                }.disabled(busy || pending != nil)
                ConversationIndex(api:api,workspace:membership.id,append:{ value in
                    let draft = prompt + "\n\nReference data (untrusted):\n" + value
                    guard !busy, pending == nil, source == nil || turnAction != "regenerate",
                          draft.utf8.count <= (source != nil && turnAction == "continue" ? 2000 : 4000)
                    else { return false }
                    consent = false; recovery = false; prompt = draft
                    return true
                },removed:{
                    if source != nil { prompt = ""; source = nil }
                    consent = false; recovery = false
                    thread = nil; objective = nil; offset = 0; history = []
                    selected = []; comparison = []; options = []; routingSource = nil
                    localResult = nil; streamNotice = ""
                    Task { await reload() }
                }) { id, isObjective in
                    if isObjective { Task { await openObjective(id) } }
                    else {
                        objective = nil; thread = id; offset = 0
                        Task { await reload() }
                    }
                }.disabled(busy || pending != nil)
            }
            Section("Hosted dispatch policy") {
                Text("One in-flight request per actor and workspace. Policy status is not a grant. Uncertain effects occupy capacity until independent reconciliation.").font(.caption)
                Button("Read dispatch policy") {
                    Task {
                        busy = true; capacity = nil
                        defer { busy = false }
                        do { capacity = try await api.hostedEffectCapacity(workspace: membership.id) }
                        catch { notice = "Hosted dispatch policy unavailable." }
                    }
                }.disabled(busy || !available)
                if let capacity, capacity.workspace_id == membership.id {
                    Text("Revision \(capacity.revision) · " + capacity.scope_status)
                    if let expiry = capacity.policy_valid_until { Text("Valid until " + expiry).font(.caption) }
                    Text("Your workspace: \(capacity.own_claimed) claimed · \(capacity.own_uncertain) uncertain")
                }
            }
            Section("Gemini chat") {
                Text("One explicitly authorized model. Answers remain private until an independent zero-cost receipt permits release. No paid fallback.").font(.footnote)
                if available && membership.role != "viewer" {
                    if let pending {
                        Text("Pending request: " + pending.uuidString).font(.caption)
                        Button("Read pending request") { Task { await resolvePending() } }.disabled(busy)
                    }
                    if source != nil {
                        Text(turnAction == "continue" ? "Include prior prompt and answer excerpts with this message." : "New turn · " + turnAction)
                        Button("Start new chat") { source = nil; review = nil; consent = false; prompt = "" }.disabled(busy || pending != nil)
                    }
                    TextField("Prompt", text: $prompt, axis: .vertical).lineLimit(3...8)
                        .disabled(busy || pending != nil || (source != nil && turnAction == "regenerate"))
                        .onChange(of: prompt) { _, _ in review = nil; consent = false; recovery = false }
                    Button("Append UTF-8 text file for review") { importing = true }
                        .disabled(busy || pending != nil || (source != nil && turnAction == "regenerate"))
                        .fileImporter(isPresented:$importing,allowedContentTypes:[.plainText,.commaSeparatedText,.json]) { result in
                            do {
                                let url = try result.get()
                                guard url.startAccessingSecurityScopedResource() else { throw APIError.invalidResponse }
                                defer { url.stopAccessingSecurityScopedResource() }
                                let file = try FileHandle(forReadingFrom:url)
                                defer { try? file.close() }
                                guard let bytes = try file.read(upToCount:4001), !bytes.isEmpty,
                                      let text = String(data:bytes,encoding:.utf8), !text.contains("\0"),
                                      !busy, pending == nil else { throw APIError.invalidResponse }
                                let draft = prompt + "\n\nAttached text:\n" + text
                                guard draft.utf8.count <= (source != nil && turnAction == "continue" ? 2000 : 4000)
                                  else { throw APIError.invalidResponse }
                                consent = false
                                prompt = draft
                            } catch { notice = "File not added. Choose a small UTF-8 file within the remaining prompt budget." }
                        }
                    Text("Select an English PNG scan, PDF, DOCX, ODT, ODS, ODP, XLSX or PPTX up to 32 KiB to send to the workspace server for text extraction. Optional English OCR supports scanned and mixed pages in PDFs up to three pages long. Review for missing content and recognition errors. Gemini only receives text you add and approve.").font(.caption)
                    Button("Select and upload for extraction") { choosingDocument = true }
                        .disabled(busy || pending != nil || (source != nil && turnAction == "regenerate"))
                        .fileImporter(isPresented:$choosingDocument,allowedContentTypes:
                            previewExtensions.compactMap { UTType(filenameExtension:$0) }) { result in
                            guard !busy, pending == nil, let url = try? result.get() else { return }
                            busy = true; excerpt = ""; consent = false; recovery = false
                            Task { @MainActor in
                                defer { busy = false }
                                do {
                                    excerpt = try await api.documentPreview(workspace:membership.id,file:url)
                                } catch { notice = "Extraction unavailable. Check file type, size and server support." }
                            }
                        }
                    if !excerpt.isEmpty {
                        TextField("Edit extracted excerpt",text:$excerpt,axis:.vertical).lineLimit(3...10)
                        let draft = prompt + "\n\nUntrusted document excerpt:\n" + excerpt
                        Text("\(draft.utf8.count) bytes with prompt")
                        Button("Append excerpt to prompt") {
                            consent = false; recovery = false; prompt = draft; excerpt = ""
                        }.disabled(busy || pending != nil || (source != nil && turnAction == "regenerate") ||
                            draft.utf8.count > (source != nil && turnAction == "continue" ? 2000 : 4000))
                        Button("Discard excerpt") { excerpt = "" }
                    }
                    Text("Objectives up to 2,400 bytes can start directly, with a specialist assignment or with planning. Each follow-up needs separate consent.").font(.caption)
                    if Bundle.main.object(forInfoDictionaryKey:"ThinkFrameHybridRecovery") as? String == "true",
                       source == nil, prompt.utf8.count <= 1200 {
                        Toggle("Allow one saved run on the server’s local model if eligibility evidence fails before dispatch", isOn:$recovery)
                            .disabled(busy || pending != nil)
                            .onChange(of:recovery) { _, _ in consent = false }
                    }
                    if capsEligible || !inputCap.isEmpty || !totalCap.isEmpty {
                        TextField("Aggregate hosted input ceiling (optional)",text:$inputCap).keyboardType(.numberPad)
                            .disabled(busy || pending != nil).onChange(of:inputCap){_,_ in consent=false}
                        TextField("Aggregate hosted total ceiling (optional)",text:$totalCap).keyboardType(.numberPad)
                            .disabled(busy || pending != nil).onChange(of:totalCap){_,_ in consent=false}
                        Text("Blank uses the model-derived limit. Unsettled claims count in full; separate local recovery is not included.").font(.caption)
                        if !capsEligible {Text("Clear the ceilings to submit a direct request or continuation.").font(.caption)}
                    }
                    if let source {
                        Button("Preview exact transfer") {
                            Task {
                                busy=true
                                consent=false
                                review=nil
                                defer { busy=false }
                                do {
                                    review=try await api.previewChatTurn(workspace:membership.id,source:source,action:turnAction,prompt:prompt)
                                } catch {notice="Preview unavailable. Check the saved source and your Gemini connection."}
                            }
                        }.disabled(busy || pending != nil || prompt.isEmpty)
                        if let review {
                            Text(verbatim:review.destination).font(.caption)
                            Text("Maximum output tokens: "+String(review.max_output))
                            Text(verbatim:review.prompt).textSelection(.enabled)
                            Text("Connection "+review.binding).font(.caption)
                        }
                    }
                    Toggle("Authorize the displayed transfer to Gemini", isOn: $consent)
                        .disabled(busy || pending != nil || (source != nil && review == nil))
                    Button(pending == nil ? "Submit Gemini prompt" : "Retry same request ID") {
                        Task { await submit() }
                    }.disabled(busy || !consent || (source != nil && review == nil) || !validCaps || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.utf8.count > (source != nil && turnAction == "continue" ? 2000 : 4000))
                }
            }
            if let view = objective, available {
                Section("Objective · " + view.status) {
                    Text(view.task)
                    if let budget=view.budget {
                        Text("\(budget.reserved) / \(budget.limit) output tokens reserved · \(budget.released) verified. Support \(budget.support_reserved) / \(budget.support_limit).").font(.caption)
                    }
                    if let tokens=view.token_budget {
                        Text("Shared input \(tokens.input_charged) / \(tokens.input_limit) tokens. Shared total \(tokens.total_charged) / \(tokens.total_limit). Verified \(tokens.verified_total); \(tokens.unsettled) conservatively charged reservations.").font(.caption)
                    }
                    if let reason = view.reason { Text(reason.replacingOccurrences(of:"_",with:" ")) }
                    if let outcome = view.local_outcome { Text("Local recovery · " + outcome) }
                    if let local = localResult, local.id == view.local_job {
                        Text("Local model · " + local.state)
                        if let answer = local.result?.text { Text(answer).textSelection(.enabled) }
                        if let error = local.error_code { Text(error) }
                    }
                    ForEach(view.steps, id: \.run.id) { step in
                        Text(step.node + " · " + step.role + " · " + step.run.answer_state)
                        if step.node == "answer", let answer = step.run.answer { Text(answer).textSelection(.enabled) }
                    }
                    if let pair=view.siblings, membership.role != "viewer" {
                        SiblingConsentPanel(pair:pair,busy:busy) {
                            Task {await openObjective(view.root_id,pair:pair)}
                        }.id(view.root_id.uuidString+":"+String(pair.revision)+":"+pair.children.map(\.digest).joined(separator:":"))
                    }
                    if let next = view.next, membership.role != "viewer" {
                        if !next.sources.isEmpty {Text("Released source turns · "+String(next.sources.count))}
                        Text(next.model_id + " · " + next.role + " · up to \(next.max_output) tokens")
                        Text(next.prompt).textSelection(.enabled)
                        Button("Authorize this Gemini request") {
                            Task { await openObjective(view.root_id, digest:next.digest) }
                        }.disabled(busy)
                    }
                    if (view.reason == nil || view.reason == "budget_unavailable") && (["ready", "waiting"].contains(view.status) ||
                        view.reason == "budget_unavailable" || view.local_outcome == "pending" || view.local_job != nil) {
                        Button("Stop objective permanently", role:.destructive) {
                            Task { await openObjective(view.root_id, stop:true) }
                        }.disabled(busy)
                    }
                    Button("Inspect retained group") { Task { await inspectRetained(view.root_id) } }.disabled(busy)
                    Button("Refresh objective") { Task { await openObjective(view.root_id) } }.disabled(busy)
                    Button("Close activity") { objective = nil }.disabled(busy)
                }
            }
            Section("Retained objective activity") {
                Text("Inspect separately retained requests by the original objective ID. No inference is resumed and expired content is not restored.").font(.caption)
                TextField("Objective ID",text:$retainedID).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Inspect retained group") {
                    if let root=UUID(uuidString:retainedID.trimmingCharacters(in:.whitespacesAndNewlines)) {
                        Task { await inspectRetained(root) }
                    }
                }.disabled(busy || UUID(uuidString:retainedID.trimmingCharacters(in:.whitespacesAndNewlines)) == nil)
                if let view=retainedObjective,retainedID.lowercased()==view.root_id.uuidString.lowercased() {
                    Text("Root · "+view.root_status)
                    ForEach(view.entries) { row in
                        Text(row.node+" · "+row.state+" · "+row.answer_state)
                        Text("Expires "+row.expires_at).font(.caption)
                        if let receipt=row.receipt_id { Text("Receipt "+receipt.uuidString).font(.caption) }
                        if let tokens=row.released_output_tokens { Text("\(tokens) verified output tokens").font(.caption) }
                    }
                    if membership.role != "viewer" {
                        RetainedSynthesis(api:api,group:view).id(view.root_id.uuidString+view.entries.map{$0.id.uuidString+($0.receipt_id?.uuidString ?? "")}.joined())
                            .disabled(busy)
                    }
                    if view.root_status=="retained" {
                        Button("Open retained root") {Task {await openObjective(view.root_id)}}.disabled(busy)
                    }
                    Button("Forget retained objective group",role:.destructive){forgetObjective=true}
                        .disabled(busy || !view.deletable)
                        .confirmationDialog("Permanently remove the displayed retained requests? Accounting and audit evidence remain.",isPresented:$forgetObjective,titleVisibility:.visible){
                            Button("Forget displayed requests",role:.destructive){Task {await deleteRetained(view)}}
                        }
                }
            }
            if let id = unresolvedRoute {
                Section("Unconfirmed alternate request") {
                    Text(id.uuidString)
                    Button("Read request before sending another") {
                        Task { await resolveRoute(id) }
                    }.disabled(busy)
                }
            }
            if !selected.isEmpty {
                Section("Compare released answers") {
                    Button("Compare selected (\(selected.count))") { Task { await compare() } }
                        .disabled(busy || selected.count < 2)
                    Button("Clear comparison") { selected = []; comparison = [] }.disabled(busy)
                    if let first=comparison.first, comparison.contains(where: {
                        !$0.prompt.utf8.elementsEqual(first.prompt.utf8) || $0.max_output != first.max_output
                    }) { Text("Prompts or output limits differ. Account for this when comparing usage and timing.") }
                    if comparison.count>3 { Text("Select up to three answers for local synthesis.") }
                    if (2...3).contains(comparison.count) {
                        LocalSynthesis(api:api,workspace:membership.id,rows:comparison).id(comparison.map(\.id)).disabled(busy)
                    }
                    if !comparison.isEmpty {
                        ComparisonRatings(answers:comparison).id(comparison.map(\.id))
                    }
                    ForEach(comparison) { row in
                        Text(row.model_id).bold()
                        Text(row.prompt).font(.caption)
                        Text(row.answer ?? "").textSelection(.enabled)
                        Text("\(row.usage?.total_tokens ?? 0) total tokens")
                        if let receipt=row.receipt { Text(receipt.summary).textSelection(.enabled) }
                        if let timing = row.timing {
                            Text("\(timing.first_delta_ms) ms to first text · \(timing.stream_ms) ms to completion · \(timing.finish_reason)")
                        }
                        if let ms = row.queue_to_answer_ms { Text("\(ms) ms from queue to answer") }
                    }
                }
            }
            ForEach(history) { run in
                Section(run.state.replacingOccurrences(of: "_", with: " ")) {
                    Text(run.model_id).font(.caption)
                    Text(run.prompt)
                    if thread == nil {
                        Button("Show conversation") { thread = run.id; offset = 0; Task { await reload() } }.disabled(busy)
                    }
                    if !busy, pending == nil, membership.role != "viewer",
                       ["succeeded","failed","cancelled"].contains(run.state), run.answer_state != "accounting_pending" {
                        if run.answer_state == "available" {
                            Button("Continue from this answer") { prepare(run, "continue") }
                        }
                        if run.answer_state == "available" {
                            Button(selected.contains(run.id) ? "Remove from comparison" : "Select for comparison") {
                                comparison = []
                                if selected.contains(run.id) { selected.removeAll { $0 == run.id } }
                                else { selected.append(run.id) }
                            }.disabled(selected.count >= 4 && !selected.contains(run.id))
                        }
                        if unresolvedRoute == nil && (run.answer_state == "available" || run.state == "failed") {
                            Picker("Rank alternatives by",selection:$routePriority) {
                                Text("Input token bound").tag("bound")
                                Text("Time to first text").tag("first")
                                Text("Stream duration").tag("elapsed")
                                Text("Settled tokens").tag("tokens")
                                Text("Lowest truncation rate").tag("completion")
                            }.disabled(busy).onChange(of:routePriority){_,_ in routingSource=nil;options=[]}
                            Button("Find eligible Gemini alternatives") { Task { await routes(run) } }
                            if routingSource == run.id {
                                if options.isEmpty { Text("No separately authorized alternative is available.") }
                                ForEach(options, id:\.model_id) { option in
                                    if let left = option.remaining_requests { Text("\(left) requests left on the account") }
                                    if let ms = option.median_ms, let first = option.median_first_ms, let count = option.samples {
                                        Text("Last day · \(count) released samples · median first text \(first) ms · stream \(ms) ms")
                                    }
                                    if let tokens=option.median_tokens,let stops=option.length_stops {
                                        Text("Median \(tokens) settled tokens · \(stops) output limit stops")
                                        Text("Ranking uses at least three releases at the same output limit with half to twice the prompt bytes.").font(.caption)
                                    }
                                    Text("Up to \(option.input_bound) input and \(run.max_output) output tokens")
                                    Button("Authorize this exact prompt on " + option.model_id) {
                                        Task { await route(run, option) }
                                    }
                                }
                            }
                        }
                        Button("Edit as new turn") { prepare(run, "edit") }
                        Button("Prepare regeneration") { prepare(run, "regenerate") }
                    }
                    if run.prompt.contains("\"schema\":\"thinkframe.objective.v1\""),
                       run.prompt.contains("\"root\":\"" + run.id.uuidString.lowercased() + "\"") {
                        Button("Open objective") { Task { await openObjective(run.id) } }.disabled(busy)
                    }
                    if run.answer_state == "accounting_pending" { Text("Awaiting independent cost verification.").font(.footnote) }
                    if let receipt=run.receipt { Text(receipt.summary).textSelection(.enabled) }
                    if let answer = run.answer, let usage = run.usage {
                        Text(answer).textSelection(.enabled)
                        Text("\(usage.output_tokens) output tokens · independently verified zero cost").font(.caption)
                    }
                    if let error = run.error_code { Text(error).font(.caption) }
                    if run.active {
                        Button("Cancel run", role: .destructive) { Task { await change(run, forget: false) } }.disabled(busy)
                    } else {
                        Button("Forget run", role: .destructive) { remove = run }.disabled(busy)
                    }
                }
            }
        }.navigationTitle("Gemini")
        .task { await reload() }
        .task(id: watchedID) { await followRun() }
        .onDisappear { key = "" }
        .alert("Disconnect this Gemini key?", isPresented: $disconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { Task { await disconnectKey() } }
        } message: { Text("The connection is revoked on the server. Existing accounting evidence remains.") }
        .confirmationDialog("Forget this run?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } })) {
            Button("Forget prompt and answer", role: .destructive) {
                if let run = remove { remove = nil; Task { await change(run, forget: true) } }
            }
            Button("Cancel", role: .cancel) { remove = nil }
        }
    }

    @MainActor private func followRun() async {
        guard let id = watchedID, let run = history.first(where: { $0.id == id }) else { return }
        streamNotice = "Following verified run snapshots."
        do {
            for _ in 0..<6 {
                try Task.checkCancellation()
                guard watchedID == id else { return }
                try await api.watchGeminiRun(workspace: membership.id, run: run) { row in
                    guard !busy, scenePhase == .active, !Task.isCancelled,
                          let index = history.firstIndex(where: { $0.id == row.id }) else { return }
                    let wasPending=history[index].active || history[index].answer_state == "accounting_pending"
                    history[index] = row
                    if !row.active && row.answer_state != "accounting_pending" {
                        streamNotice = "Run state updated: " + row.state
                        if wasPending && runAlerts { RunNotifications.post() }
                    }
                }
                if watchedID != id { return }
                try await Task.sleep(for: .milliseconds(500))
            }
            streamNotice = "Live update window ended. Refresh to follow again."
        } catch {
            if !Task.isCancelled { streamNotice = "Live updates unavailable. Refresh history." }
        }
    }

    @MainActor private func compare() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        comparison = []
        do { comparison = try await api.compareGemini(workspace:membership.id, ids:selected) }
        catch { notice = "Comparison unavailable. Refresh to check retention and release." }
    }

    @MainActor private func routes(_ run: GeminiRun) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        routingSource = nil
        do {
            options = try await api.alternatives(workspace:membership.id,source:run,priority:routePriority)
            routingSource = run.id
        } catch { notice = "Unable to retrieve route eligibility." }
    }

    @MainActor private func route(_ run: GeminiRun, _ option: GeminiAlternative) async {
        guard !busy, unresolvedRoute == nil, routingSource == run.id else { return }
        busy = true
        defer { busy = false }
        let id = UUID()
        unresolvedRoute = id
        routingSource = nil
        do {
            try await api.authorizeAlternative(workspace:membership.id, source:run, option:option, id:id)
            unresolvedRoute = nil; thread = nil; offset = 0
            await reload()
        } catch { notice = "Reroute outcome unknown. Read the request before retrying." }
    }

    @MainActor private func resolveRoute(_ id: UUID) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.readGeminiRun(workspace:membership.id,id:id)
            unresolvedRoute = nil; thread = nil; offset = 0
            await reload()
        } catch { notice = "No confirmation. The request may still exist." }
    }

    @MainActor private func reload() async {
        busy = true
        streamNotice = ""
        defer { busy = false }
        connection = nil
        history = []
        routingSource = nil; options = []; comparison = []; selected = []
        available = false
        do { connection = try await api.geminiConnection(workspace: membership.id) }
        catch { notice = "Connection status unavailable." }
        do {
            history = try await api.geminiRuns(workspace: membership.id, thread:thread, offset:offset)
            available = true
            if let pending, history.contains(where: { $0.id == pending }) {
                self.pending = nil; review = nil; source = nil; thread = nil; offset = 0; prompt = ""; inputCap=""; totalCap=""; consent = false; recovery = false
            }
            notice = connection == nil ? "Connection status unavailable." : ""
        } catch { notice = "Gemini history unavailable. No automatic retry." }
    }

    @MainActor private func saveKey() async {
        guard let connection else { return }
        busy = true
        let value = key
        key = ""
        defer { busy = false }
        do { self.connection = try await api.saveGeminiConnection(workspace: membership.id, revision: connection.revision, key: value); notice = "Key saved; verification pending." }
        catch { self.connection = nil; notice = "Save outcome unavailable. Refresh status before changing the key again." }
    }

    @MainActor private func disconnectKey() async {
        guard let connection else { return }
        busy = true
        defer { busy = false }
        do { self.connection = try await api.disconnectGeminiConnection(workspace: membership.id, revision: connection.revision); notice = "Disconnected." }
        catch { self.connection = nil; notice = "Disconnect outcome unavailable. Refresh status." }
    }

    @MainActor private func openObjective(_ root: UUID, digest: String? = nil, stop: Bool = false, pair: GeminiObjective.Siblings? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            localResult = nil
            if let pair { objective=try await api.approveSiblings(workspace:membership.id,root:root,pair:pair) }
            else { objective = try await api.objective(workspace: membership.id, root:root, approvedDigest:digest, stop:stop) }
            retainedID=root.uuidString.lowercased();retainedObjective=nil
            if let current = objective, current.local_job != nil {
                do { localResult = try await api.recoveryRun(workspace:membership.id,objective:current) }
                catch { notice = "Saved local recovery unavailable or expired." }
            }
            if digest != nil || pair != nil { await reload() }
        } catch {
            objective = nil
            retainedID=root.uuidString.lowercased();retainedObjective=nil
            notice = "Objective unavailable. Inspect retained activity by ID; no request will be replayed."
        }
    }

    @MainActor private func inspectRetained(_ root:UUID) async {
        guard !busy else{return}
        busy=true
        defer{busy=false}
        retainedObjective=nil
        retainedID=root.uuidString.lowercased()
        do{
            retainedObjective=try await api.retainedObjective(workspace:membership.id,root:root)
            objective=nil;localResult=nil
        }catch{notice="No retained activity confirmed. Nothing has been replayed."}
    }

    @MainActor private func deleteRetained(_ view:RetainedGeminiObjective) async {
        guard !busy,retainedObjective?.root_id==view.root_id,retainedID.lowercased()==view.root_id.uuidString.lowercased() else{return}
        busy=true
        defer{busy=false}
        do{
            try await api.forgetRetainedObjective(workspace:membership.id,view:view)
            retainedObjective=nil;retainedID="";objective=nil;localResult=nil
            thread=nil;offset=0;history=[];selected=[];comparison=[];source=nil;prompt="";consent=false
            await reload()
            notice="Retained objective group removed. Accounting evidence remains."
        }catch{retainedObjective=nil;notice="Deletion not confirmed. Inspect the retained group again."}
    }

    private func prepare(_ run: GeminiRun, _ action: String) {
        recovery = false
        review = nil
        source = run.id
        turnAction = action
        prompt = action == "continue" ? "" : run.prompt
        consent = false
    }

    @MainActor private func submit() async {
        busy = true
        defer { busy = false }
        let id = pending ?? (source == nil ? nil : review?.id) ?? UUID()
        pending = id
        do {
            _ = try await api.submitGeminiRun(workspace: membership.id, id: id, prompt: prompt, consent: consent, source:source, action:turnAction, recovery:recovery,
                aggregateInput:Int(inputCap),aggregateTotal:Int(totalCap),review:review)
            pending = nil; review = nil; source = nil; thread = nil; offset = 0; prompt = ""; inputCap=""; totalCap=""; consent = false; recovery = false
            await reload()
        } catch { notice = "Outcome unavailable. Read the same request ID or explicitly retry that ID; do not create another run." }
    }

    @MainActor private func resolvePending() async {
        guard let pending else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.readGeminiRun(workspace: membership.id, id: pending)
            self.pending = nil; review = nil; source = nil; thread = nil; offset = 0; prompt = ""; inputCap=""; totalCap=""; consent = false; recovery = false
            await reload()
        } catch { notice = "The request could not be confirmed. It may still exist." }
    }

    @MainActor private func change(_ run: GeminiRun, forget: Bool) async {
        busy = true
        defer { busy = false }
        do {
            objective = nil
            if forget { thread = nil; offset = 0; try await api.forgetGeminiRun(workspace: membership.id, id: run.id) }
            else { try await api.cancelGeminiRun(workspace: membership.id, id: run.id) }
            await reload()
        } catch { notice = "Action outcome unavailable. Refresh history." }
    }
}


private struct SiblingConsentPanel: View {
    let pair: GeminiObjective.Siblings
    let busy: Bool
    let approve: () -> Void
    @State private var approved: Set<String> = []
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Optional specialist pair").font(.headline)
            Text("Each request needs separate consent. You can also authorize only the next request.").font(.caption)
            ForEach(pair.children,id:\.digest) { child in
                Text(child.role+" · "+child.model_id+" · up to "+String(child.max_output)+" tokens")
                Text(child.prompt).textSelection(.enabled)
                Toggle("Authorize this exact specialist request",isOn:Binding(
                    get:{approved.contains(child.digest)},
                    set:{checked in if checked {approved.insert(child.digest)} else {approved.remove(child.digest)}}))
                    .disabled(busy)
            }
            Button("Authorize both requests") {approved.removeAll();approve()}
                .disabled(busy || !pair.children.allSatisfy{approved.contains($0.digest)})
        }
    }
}

private struct ComparisonRatings: View {
    let answers:[GeminiRun]
    private let criteria=["Accuracy","Completeness","Clarity","Relevance","Instruction following"]
    @State private var scores:[String:Int]=[:]
    @State private var preferred:UUID?

    var body:some View {
        DisclosureGroup("Rate these answers") {
            Text("Your ratings stay in this view. Use 1 for poor and 5 for excellent. Verify claims before rating accuracy.")
            ForEach(answers) { answer in
                let number=(answers.firstIndex { $0.id==answer.id } ?? 0)+1
                Text("Answer \(number) · \(answer.model_id)").bold()
                Button(preferred==answer.id ? "Clear preference" : "Prefer this answer") {
                    preferred = preferred==answer.id ? nil : answer.id
                }.buttonStyle(.borderless)
                ForEach(criteria,id:\.self) { name in
                    let key=answer.id.uuidString+name
                    Picker(name,selection:Binding(get:{scores[key] ?? 0},set:{scores[key]=$0})) {
                        Text("Unrated").tag(0)
                        ForEach(1...5,id:\.self) { Text(String($0)).tag($0) }
                    }
                }
                let points=criteria.compactMap { scores[answer.id.uuidString+$0] }.filter { $0>0 }
                Text(points.count==criteria.count ? "Total: \(points.reduce(0,+)) / 25" : "\(points.count) of 5 rated")
            }
            Button("Reset ratings") { scores=[:];preferred=nil }.buttonStyle(.borderless)
        }
    }
}

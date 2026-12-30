import SwiftUI

@main
struct ThinkFrameApp: App {
    @UIApplicationDelegateAdaptor(RunNotificationDelegate.self) private var notificationDelegate
    var body: some Scene { WindowGroup { RootView() } }
}

struct RootView: View {
    @State private var api = NativeAPI()
    @State private var registration:URL?
    @State private var recovery:URL?
    @State private var email = ""
    @State private var password = ""
    @State private var memberships: [Membership] = []
    @State private var signedIn = false
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Group {
                if signedIn {
                    List {
                        if memberships.isEmpty { Text("No accessible workspaces.").foregroundStyle(.secondary) }
                        ForEach(memberships) { membership in
                            NavigationLink {
                                WorkspaceView(api: api, membership: membership)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(membership.workspaces?.name ?? "Workspace")
                                    Text(membership.role).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("Refresh workspaces") { Task { await load() } }.disabled(busy)
                        NavigationLink("Session security") { AccountAssurance(api:api) }.disabled(busy)
                        Button("Sign out", role: .destructive) { Task { await logout() } }.disabled(busy)
                    }
                } else {
                    Form {
                        TextField("Email", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                        Button("Sign in") { Task { await login() } }.disabled(busy || email.isEmpty || password.isEmpty)
                        if let registration,let recovery {
                            Section("Account help"){
                                Link("Create account",destination:registration)
                                Link("Reset password",destination:recovery)
                                Text("Complete email confirmation or recovery in your browser, then sign in here.").font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle("ThinkFrame")
            .safeAreaInset(edge: .bottom) {
                if busy { ProgressView().padding() }
                if !message.isEmpty { Text(message).font(.footnote).padding().accessibilityLabel(message) }
            }
        }
        .task {
            registration=try? await api.accountLink(register:true)
            recovery=try? await api.accountLink(register:false)
            do { if try await api.restore() { signedIn = true; await load() } }
            catch { message = "Unable to restore the secure session." }
        }
    }
    @MainActor private func login() async {
        busy = true; message = ""
        defer { busy = false; password = "" }
        do { try await api.signIn(email: email, password: password); signedIn = true; await load() }
        catch { message = "Sign-in unavailable. Check your account and approved server configuration." }
    }
    @MainActor private func load() async {
        busy = true
        defer { busy = false }
        do { memberships = try await api.workspaces(); message = "" }
        catch { memberships = []; message = "Unable to load workspaces. Sign in again if the session has expired." }
    }
    @MainActor private func logout() async {
        busy = true
        defer { busy = false }
        RunNotifications.clear()
        do { try await api.signOut(); signedIn = false; memberships = []; message = "Signed out on this device." }
        catch { message = "Secure sign-out could not be completed." }
    }
}

struct WorkspaceView: View {
    @Environment(\.scenePhase) private var scenePhase
    let api: NativeAPI
    let membership: Membership
    @State private var prompt = ""
    @State private var answer = ""
    @State private var busy = false
    @State private var liveID: UUID?
    @State private var liveNotice = ""
    var body: some View {
        Form {
            Section("New Chat · local") {
                Text("Uses the approved local model only. Hosted Gemini is not invoked.").font(.footnote)
                TextField("Message", text: $prompt, axis: .vertical).lineLimit(3...8).disabled(busy)
                Button("Send to local model") {
                    Task {
                        busy = true; answer = ""; liveNotice = ""
                        defer { busy = false }
                        do { answer = try await api.localChat(workspace: membership.id, prompt: prompt).text }
                        catch { answer = "Local AI unavailable or access denied." }
                    }
                }.disabled(busy || prompt.isEmpty || prompt.utf8.count > 4096 || membership.role == "viewer")
                Button("Start live local response") {
                    guard liveID == nil,!busy else { return }
                    busy=true;answer="";liveNotice="Receiving live local text."
                    liveID=UUID()
                }.disabled(busy || scenePhase != .active || prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || prompt.utf8.count>4096 || membership.role=="viewer")
                if liveID != nil {
                    Button("Cancel streaming",role:.destructive) { cancelStream() }
                }
                if !liveNotice.isEmpty {Text(liveNotice).font(.caption)}
                if busy { ProgressView() }
                if !answer.isEmpty { Text(answer).textSelection(.enabled) }
            }
            DisclosureGroup("Workspace and activity") {
                Text(membership.workspaces?.name ?? "Workspace")
                Text("Role: " + membership.role)
                if ["owner","admin"].contains(membership.role){
                    NavigationLink("Usage and limits"){Administration(api:api,workspace:membership.id)}
                    NavigationLink("Workspace and organization audit activity"){AuditActivityView(api:api,membership:membership)}
                }
            }
            if membership.workspaces?.kind == "organization" {
                Section("Organization sharing") {
                    NavigationLink("Approvals") { ApprovalView(api: api, membership: membership) }
                    if membership.role != "viewer" { NavigationLink("Projects") { Boards(api:api, workspace:membership.id) } }
                }
            }
            if membership.role != "viewer" {
                DisclosureGroup("Objectives and automation") {
                    NavigationLink("Objective routing") { ObjectiveRouting(api:api,workspace:membership.id) }
                    NavigationLink("Agents and workflows") { Templates(api:api,workspace:membership.id) }
                    NavigationLink("Schedules") { Schedules(api:api,workspace:membership.id) }
                }
                DisclosureGroup("Knowledge and creation") {
                    NavigationLink("Knowledge and memory") { KnowledgeView(api:api,workspace:membership.id).id(membership.id) }
                    NavigationLink("Productivity studios") { Studios(api:api,workspace:membership.id) }
                    NavigationLink("Private media") { MediaLibrary(api:api,workspace:membership.id) }
                }
                DisclosureGroup("Connections and requests") {
                    NavigationLink("Integrations and connector activity") { ConnectorsView(api:api,membership:membership) }
                    NavigationLink("My training requests and results") { TrainingView(api:api,membership:membership) }
                }
            }
            if membership.role=="viewer" {
                NavigationLink("Retained knowledge lifecycle") {KnowledgeLifecycleView(api:api,workspace:membership.id)}
            }
            DisclosureGroup("Personal providers") {
                NavigationLink("Gemini connection and chat") { GeminiView(api: api, membership: membership) }
                NavigationLink("Personal Providers & BYOK") {
                    ProviderPolicyView(api: api, workspace: membership.id).id(membership.id)
                }
            }
            Section("Chat history") {
                NavigationLink("Chat and team runs") { LocalRunsView(api: api, membership: membership) }
            }
            Section("Private device draft") {
                if membership.role != "viewer" {
                    NavigationLink("Open local draft") { DraftView(api: api,membership: membership) { value in prompt = value; answer = "" } }
                }
            }
        }.navigationTitle(membership.workspaces?.name ?? "Workspace")
        .task(id:liveID) { await followLocalText() }
        .onDisappear { if liveID != nil {cancelStream()} }
        .onChange(of:scenePhase) { _,phase in if phase != .active && liveID != nil {cancelStream()} }
    }

    @MainActor private func cancelStream() {
        liveID=nil;busy=false;answer=""
        liveNotice="Live request cancelled. No automatic retry."
    }
    @MainActor private func followLocalText() async {
        guard let id=liveID else {return}
        let submitted=prompt
        do {
            let result=try await api.streamLocalChat(workspace:membership.id,requestID:id,prompt:submitted){text in
                guard liveID==id,scenePhase == .active,!Task.isCancelled else {return}
                answer=text
            }
            try Task.checkCancellation()
            if liveID==id {
                answer=result.text
                liveNotice="Complete. "+String(result.completion_tokens)+" output tokens. No hosted provider charge."
            }
        }catch{
            if liveID==id {
                answer=""
                liveNotice=Task.isCancelled ? "Stream cancelled." : "Local stream interrupted. No automatic retry."
            }
        }
        if liveID==id {liveID=nil;busy=false}
    }
}

struct LocalRunsView: View {
    @Environment(\.scenePhase) private var scenePhase
    let api: NativeAPI
    let membership: Membership
    @State private var history: [LocalRun] = []
    @State private var prompt = ""
    @State private var mode = "chat"
    @State private var policy = LocalPolicy()
    @State private var tool = ""
    @State private var recipient = "answer"
    @State private var confirmInspection=false
    @State private var mixed=false
    @State private var mixedJSON=LocalMixedPlan.example
    @State private var revokeTask:String?
    private var mixedPlan:LocalMixedPlan? { mixed && mode=="team" ? LocalMixedPlan.parse(mixedJSON,policy:policy) : nil }
    @State private var collection = ""
    @State private var documents = false
    @State private var memories = false
    @State private var parent: UUID?
    @State private var pendingID = UUID()
    @State private var busy = false
    @State private var notice = ""
    @State private var remove: LocalRun?
    @State private var revoke: LocalRun?
    @State private var available = false
    @State private var streamNotice = ""
    @State private var runAlerts = false
    private var watchedID: UUID? {
        scenePhase == .active && !busy ? history.first(where: { $0.active })?.id : nil
    }

    var body: some View {
        Form {
            Section("Local storage only") {
                Text("Requires the approved local database and model. Chat continuation uses the previous turn; team runs delegate when the objective benefits from specialist work.").font(.footnote)
                Button("Refresh runs") { Task { await reload() } }.disabled(busy)
                if !notice.isEmpty { Text(notice).font(.footnote) }
                if !streamNotice.isEmpty { Text(streamNotice).font(.caption) }
                RunNotificationControl(enabled:$runAlerts)
                if busy { ProgressView() }
                if available && membership.role != "viewer" {
                    Picker("Mode", selection: $mode) { Text("Chat").tag("chat"); Text("Team").tag("team") }
                        .onChange(of: mode) { _, _ in tool="";recipient="answer";mixed=false; parent = nil; pendingID = UUID() }
                    if mode == "team" {
                        DisclosureGroup("Allowed specialists and budget") {
                            ForEach(LocalPolicy.specialties,id:\.self) { role in
                                Toggle(role.capitalized,isOn:Binding(get:{ policy.roles.contains(role) },set:{ enabled in
                                    policy.roles = LocalPolicy.specialties.filter { $0 == role ? enabled : policy.roles.contains($0) }
                                }))
                            }
                            Stepper("Support tokens up to \(policy.support_tokens)",value:$policy.support_tokens,in:0...768,step:64)
                            Stepper("Parallel slots \(policy.parallelism)",value:$policy.parallelism,in:1...2)
                            Text("The planner may use fewer specialists. Zero support tokens or no roles requests one direct answer.").font(.caption)
                        }.disabled(busy).onChange(of:policy) { _,_ in tool="";recipient="answer"; pendingID = UUID() }
                        Toggle("Explicit model and tool graph",isOn:$mixed)
                            .disabled(busy).onChange(of:mixed){_,_ in tool="";pendingID=UUID()}
                        if mixed {
                            Text("Edit up to three ordered nodes. Tool nodes inspect only the exact original prompt. The final answer is added automatically.").font(.caption)
                            TextEditor(text:$mixedJSON).frame(minHeight:160).font(.system(.caption,design:.monospaced))
                                .disabled(busy).onChange(of:mixedJSON){_,_ in pendingID=UUID()}
                            if mixedPlan==nil {Text("Invalid graph or specialist policy.").foregroundStyle(.secondary)}
                        } else {
                        DisclosureGroup("One-time sandbox access") {
                            Picker("Recipient",selection:$recipient){
                                ForEach(["answer"]+policy.roles,id:\.self){Text($0).tag($0)}
                            }.onChange(of:recipient){_,_ in tool="";pendingID=UUID()}
                            Picker("Inspect this prompt once",selection:$tool){
                                Text("No access").tag("")
                                Text("Text statistics").tag("text_stats")
                                Text("SHA-256").tag("sha256")
                                Text("Count changed lines").tag("line_diff")
                            }.onChange(of:tool){_,_ in pendingID=UUID()}
                            if tool=="line_diff"{Text("Separate two versions with a line containing --- revised ---")}
                            Text("Only the first matching role may inspect this prompt. No retrieved content is sent to the tool.")
                        }.disabled(busy)
                        }
                    }
                    if let parent {
                        Text("Continuing: " + parent.uuidString)
                        Button("Start new conversation") { self.parent = nil; pendingID = UUID() }
                    }
                    TextField("Message", text: $prompt, axis: .vertical).lineLimit(3...8)
                        .onChange(of: prompt) { _, _ in pendingID = UUID() }
                    if parent == nil {
                        Toggle("Retrieve visible documents", isOn:$documents)
                            .onChange(of: documents) { _, _ in pendingID = UUID() }
                        if documents {
                            TextField("Collection name (blank for all)", text:$collection)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onChange(of:collection) { _,_ in pendingID = UUID() }
                        }
                        Toggle("Use visible memories", isOn:$memories)
                            .onChange(of: memories) { _, _ in pendingID = UUID() }
                        if documents || memories {
                            Text("Requires local semantic retrieval. Saved responses can retain excerpts after expiry.").font(.caption)
                        }
                    }
                    Button("Queue run") {
                        if mode=="team" && (mixed || !tool.isEmpty) {confirmInspection=true}
                        else {Task {await submit()}}
                    }.alert("Authorize the selected tool permissions?",isPresented:$confirmInspection){
                        Button("Queue and authorize"){Task {await submit()}}
                        Button("Cancel",role:.cancel){}
                    }message:{Text((mixed ? mixedJSON : recipient+" · "+tool)+"\n\nExact tool input:\n"+prompt)}
                        .disabled(busy || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.utf8.count > (mode == "team" ? 2000 : 4000) || (mixed && mode=="team" && mixedPlan==nil))
                }
            }
            ForEach(history) { run in
                Section(run.mode.capitalized + " · " + run.state) {
                    Text(run.prompt)
                    if let route=run.model_route { Text("Bound model: "+route.alias).font(.caption).textSelection(.enabled) }
                    if let budget=run.prompt_accounting {
                        if !budget.nodes.isEmpty { Text(verbatim:budget.summary).font(.caption) }
                        if !run.active && budget.unresolved {
                            Text("Some model calls have no confirmed usage. Review the steps before retrying.")
                        }
                        DisclosureGroup("Shared tokens remaining · \(budget.input_remaining) input · \(budget.output_remaining) output") {
                            ForEach(budget.nodes,id: \.node) { receipt in
                                Text(verbatim:receipt.label).font(.caption)
                            }
                        }
                    }
                    if let grant=run.grant {
                        Text(grant.agent+" · "+grant.tool+" · "+(run.tool_revoked_at != nil ? "revoked" : (run.tool_state ?? (run.active ? "available":"unused"))))
                        if let task=run.tool_task_id {Text("Assignment: "+task).font(.caption)}
                        if let invocation=run.tool_invocation {Text(invocation.uuidString).font(.caption)}
                        if run.canRevokeTool { Button("Revoke unused permission", role:.destructive) { revokeTask=nil;revoke = run }.disabled(busy) }
                    }
                    ForEach(run.node_tool_activity ?? []) { item in
                        Text(item.task_id+" · "+item.agent+" · "+item.tool+" · "+item.label)
                        Text("Payload "+item.payload_digest+" · Expires "+item.expires_at).font(.caption)
                        if let invocation=item.invocation_id {Text(invocation.uuidString).font(.caption)}
                        if run.active && item.canRevoke {
                            Button("Revoke "+item.task_id,role:.destructive){revokeTask=item.task_id;revoke=run}.disabled(busy)
                        }
                    }
                    ForEach(Array((run.knowledge_refs ?? []).enumerated()), id: \.offset) { _, ref in
                        Text(ref.kind + " · " + ref.id.uuidString).font(.caption)
                        if let ordinal = ref.ordinal, let revision = ref.revision {
                            Text("Excerpt \(ordinal) · " + revision).font(.caption)
                        }
                    }
                    if let activity = run.activity, run.result == nil {
                        ForEach(activity) { step in
                            Text(step.id + " · " + step.role.capitalized + " · " + step.state)
                                .font(.caption)
                        }
                    }
                    if let result = run.result {
                        Text(result.text).textSelection(.enabled)
                        if let steps = result.steps, steps.count > 1 {
                            Text("Agent activity").font(.headline)
                            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                                Text(step.role.capitalized)
                            }
                        }
                        if let missed = result.incomplete_tasks, !missed.isEmpty {
                            Text("Some specialist assignments could not be completed.").font(.caption)
                        }
                    }
                    if let error = run.error_code { Text(error).font(.caption) }
                    if run.active {
                        Button("Cancel run", role: .destructive) {
                            Task { await change(run, forget: false) }
                        }.disabled(busy)
                    } else {
                        if run.state == "succeeded" && run.mode == "chat" {
                            Button("Continue from this turn") { mode = "chat"; parent = run.id; pendingID = UUID() }.disabled(busy)
                        }
                        Button("Forget run", role: .destructive) { remove = run }.disabled(busy)
                    }
                }
            }
        }.navigationTitle("Local runs")
        .task { await reload() }
        .task(id: watchedID) { await followRun() }
        .alert("Forget this local run?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } })) {
            Button("Cancel", role: .cancel) { remove = nil }
            Button("Forget", role: .destructive) {
                if let run = remove { remove = nil; Task { await change(run, forget: true) } }
            }
        } message: { Text("The saved prompt and result will be removed if the run has no active dependent work.") }
        .confirmationDialog("Revoke this unused tool permission?", isPresented: Binding(get:{revoke != nil},set:{if !$0 {revoke=nil}}), titleVisibility:.visible) {
            Button("Revoke",role:.destructive) { if let run=revoke { let task=revokeTask;revoke=nil;revokeTask=nil; Task { await revokeTool(run,task:task) } } }
            Button("Cancel",role:.cancel) { revoke=nil }
        }
    }

    @MainActor private func followRun() async {
        guard let id = watchedID, let run = history.first(where: { $0.id == id }) else { return }
        streamNotice = "Following saved run updates."
        do {
            for _ in 0..<6 {
                try Task.checkCancellation()
                guard watchedID == id else { return }
                try await api.watchLocalRun(workspace: membership.id, run: run) { row in
                    guard !busy, scenePhase == .active, !Task.isCancelled,
                          let index = history.firstIndex(where: { $0.id == row.id }) else { return }
                    let wasActive=history[index].active
                    history[index] = row
                    if !row.active {
                        streamNotice = "Run state updated: " + row.state
                        if wasActive && runAlerts { RunNotifications.post() }
                    }
                }
                if watchedID != id { return }
                try await Task.sleep(for: .milliseconds(500))
            }
            streamNotice = "Live update window ended. Refresh to follow again."
        } catch {
            if !Task.isCancelled { streamNotice = "Live updates unavailable. Refresh runs." }
        }
    }

    @MainActor private func reload() async {
        busy = true
        streamNotice = ""
        defer { busy = false }
        do { history = try await api.localRuns(workspace: membership.id); available = true; notice = "" }
        catch { history = []; available = false; notice = "Saved local AI is unavailable or access was denied." }
    }
    @MainActor private func submit() async {
        guard !mixed || mode != "team" || mixedPlan != nil else {return}
        busy = true
        defer { busy = false }
        do {
            _ = try await api.submitLocalRun(workspace: membership.id,id: pendingID,prompt: prompt,mode: mode,parent: parent,
                documents:parent == nil && documents,memories:parent == nil && memories,
                collection:collection.trimmingCharacters(in:.whitespacesAndNewlines),
                policy:mode == "team" ? policy : nil,
                grant:mode=="team" && !mixed && !tool.isEmpty ? LocalToolGrant(agent:recipient,tool:tool) : nil,
                explicitPlan:mixedPlan)
            tool="";recipient="answer"
            documents = false; memories = false; collection = ""
            prompt = ""; parent = nil; pendingID = UUID()
            await reload()
        } catch { notice = "Run outcome unavailable. Refresh before changing or retrying the request." }
    }
    @MainActor private func revokeTool(_ run:LocalRun,task:String?) async {
        busy=true; defer {busy=false}
        do {
            if let task {try await api.revokeLocalNodeTool(workspace:membership.id,run:run,task:task)}
            else {try await api.revokeLocalTool(workspace:membership.id,run:run)}
            await reload()
        }
        catch {notice="Revocation outcome unavailable. Refresh before retrying."}
    }
    @MainActor private func change(_ run: LocalRun, forget: Bool) async {
        busy = true
        defer { busy = false }
        do {
            if forget { try await api.forgetLocalRun(workspace: membership.id,id: run.id) }
            else { try await api.cancelLocalRun(workspace: membership.id,id: run.id) }
            await reload()
        } catch { notice = "Action outcome unavailable. Refresh the run list." }
    }
}

private struct AccountAssurance:View {
    let api:NativeAPI
    @Environment(\.scenePhase) private var scene
    @State private var identity:(UUID,[UUID])?
    @State private var selected=0
    @State private var code=""
    @State private var others=false
    @State private var pending=false
    @State private var message="Loading authenticators…"

    var body:some View {
        Form {
            if let identity,!identity.1.isEmpty {
                Picker("Authenticator",selection:$selected) {
                    ForEach(identity.1.indices,id:\.self){ index in
                        Text("Authenticator \(index+1)").tag(index)
                    }
                }.onChange(of:selected){_,_ in code=""}
                SecureField("Six-digit code",text:$code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                Toggle("Also sign out other sessions, including Admin",isOn:$others)
                if others {Text("Existing access tokens may remain valid until expiry.").font(.caption)}
                Button("Verify this session") {
                    let value=code
                    let factor=identity.1[selected]
                    let revoke=others
                    code="";pending=true;message="Verifying…"
                    Task {
                        defer {pending=false;others=false}
                        do {
                            try await api.verifyAuthenticator(actor:identity.0,factor:factor,code:value,others:revoke)
                            message=revoke ? "Verified. Other sessions cannot refresh." : "This session is verified at AAL2."
                        } catch {message="Could not confirm the request. Check your session and use a fresh code."}
                    }
                }.disabled(code.utf8.count != 6)
            }
            if !message.isEmpty {Text(message)}
        }
        .disabled(pending)
        .navigationTitle("Session security")
        .onChange(of:scene){_,phase in if phase != .active {code="";others=false}}
        .task {
            do {
                let loaded=try await api.authenticators()
                identity=loaded
                message=loaded.1.isEmpty ? "No verified authenticator on this account." : ""
            } catch {message="Could not confirm authenticators. Sign in again."}
        }
    }
}

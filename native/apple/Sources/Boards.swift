import SwiftUI

private struct BoardPage: Decodable {
    struct Project: Decodable, Identifiable {
        let id, owner_id: UUID
        let name: String
        let revision: Int
    }
    struct Work: Decodable, Identifiable {
        let id, assigned: UUID
        let title, state: String
        let due: String?
        let dependencies, blocked_by, missing_dependencies, dependents, reopen_blocked_by:[UUID]
        let readiness:String
        let dependency_reason:String?
        let allowed_states:[String]
        let can_edit_dependencies,can_discard:Bool
    }
    struct Edit: Decodable, Identifiable {
        let id, author, artifact, proposer: UUID
        let version: Int
        let replacement: String
    }
    let edits: [Edit]?
    let actor_id, workspace_id: UUID
    let boards: [Project]
    let members: [UUID]?
    let tasks: [Work]?
    let artifacts: [StudioAsset]?
    let dependency_limit:Int
    let execution_authorized:Bool
    let command_id:UUID?
    let dependency_receipt:DependencyReceipt?
    let reused:Bool?

    struct DependencyReceipt:Decodable {
        let id,board,task:UUID
        let previous_revision,revision:Int
        let dependencies:[UUID]
        let changed:Bool
        let created_at:String
    }

    func validate(_ workspace: UUID, _ actor: UUID, _ id: UUID?, _ command:[String:Any],_ before:BoardPage?) throws {
        guard workspace_id == workspace, actor_id == actor, dependency_limit==16,!execution_authorized,boards.count <= 100,
              boards.allSatisfy({(1...2_147_483_647).contains($0.revision) && !$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.name.unicodeScalars.count<=80}),
              Set(boards.map(\.id)).count == boards.count else { throw APIError.invalidResponse }
        if let id {
            guard boards.count == 1, let row = boards.first, row.id == id,
                  let members, members.count <= 25, Set(members).count==members.count,members.contains(actor), members.contains(row.owner_id),
                  (edits ?? []).count <= 12, (edits ?? []).allSatisfy({
                      ($0.author == actor || $0.proposer == actor) && members.contains($0.proposer) && members.contains($0.author)
                  }),
                  let tasks, tasks.count <= 100,Set(tasks.map(\.id)).count==tasks.count,tasks.allSatisfy({members.contains($0.assigned)}),
                  let artifacts, artifacts.count <= 20, artifacts.allSatisfy({
                      $0.kind == "artifact" && $0.workspace_id == workspace && members.contains($0.actor_id)
                  }) else { throw APIError.invalidResponse }
            let known=Set(tasks.map(\.id))
            for work in tasks {
                guard ["planned","active","done"].contains(work.state),!work.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,work.title.unicodeScalars.count<=200,
                      canonicalProjectIDs(work.dependencies,16),canonicalProjectIDs(work.blocked_by,16),canonicalProjectIDs(work.missing_dependencies,16),
                      canonicalProjectIDs(work.dependents,100),canonicalProjectIDs(work.reopen_blocked_by,100),!work.dependencies.contains(work.id),
                      Set(work.blocked_by).isSubset(of:Set(work.dependencies)),Set(work.missing_dependencies).isSubset(of:Set(work.blocked_by)),
                      Set(work.missing_dependencies)==Set(work.dependencies).subtracting(known),Set(work.dependents).isSubset(of:known),Set(work.reopen_blocked_by).isSubset(of:known),
                      ["ready","blocked"].contains(work.readiness),(work.readiness=="ready")==work.blocked_by.isEmpty,
                      (work.dependency_reason==nil)==(work.readiness=="ready"),work.dependency_reason.map({["dependencies_incomplete","dependency_unavailable","dependency_cycle"].contains($0)}) ?? true,
                      work.allowed_states.count<=3,Set(work.allowed_states).count==work.allowed_states.count,!work.allowed_states.contains(work.state),
                      work.allowed_states.allSatisfy({["planned","active","done"].contains($0)}) else {throw APIError.invalidResponse}
            }
        } else if members != nil || tasks != nil || artifacts != nil || edits != nil {throw APIError.invalidResponse}
        let action=command["action"] as? String ?? "list"
        if action=="set_dependencies" {
            guard let receipt=dependency_receipt,let reused,let requested=command["dependencies"] as? [String],
                  let requestedID=command["command_id"] as? String,let taskID=command["item"] as? String,
                  let expected=command["revision"] as? Int,command["consent"] as? Bool==true,
                  command_id==UUID(uuidString:requestedID),receipt.id==command_id,receipt.board==id,receipt.task==UUID(uuidString:taskID),
                  receipt.previous_revision==expected,(1...2_147_483_647).contains(receipt.previous_revision),(1...2_147_483_647).contains(receipt.revision),
                  receipt.revision==receipt.previous_revision+(receipt.changed ? 1:0),canonicalProjectIDs(receipt.dependencies,16),!receipt.dependencies.contains(receipt.task),
                  receipt.dependencies.map({$0.uuidString.lowercased()})==requested,projectTimestamp(receipt.created_at),
                  boards.count==1,boards[0].revision>=receipt.revision else {throw APIError.invalidResponse}
            if !reused {
                guard let before,let old=before.tasks?.first(where:{$0.id==receipt.task}),before.workspace_id==workspace,before.actor_id==actor,
                      before.boards.count==1,before.boards[0].id==id,before.boards[0].revision==expected,old.can_edit_dependencies,
                      receipt.changed==(old.dependencies != receipt.dependencies),boards[0].revision==receipt.revision,
                      tasks?.first(where:{$0.id==receipt.task})?.dependencies==receipt.dependencies else {throw APIError.invalidResponse}
            }
        } else {
            guard command_id==nil,dependency_receipt==nil,reused==nil else {throw APIError.invalidResponse}
            if action=="delete" {guard boards.isEmpty else {throw APIError.invalidResponse}}
            else if action=="create" {guard boards.count==1,boards[0].revision==1,boards[0].owner_id==actor else {throw APIError.invalidResponse}}
            else if !["list","read"].contains(action) {
                guard let expected=command["revision"] as? Int,expected<2_147_483_647,boards.count==1,boards[0].revision==expected+1 else {throw APIError.invalidResponse}
            }
        }
    }
}

private func canonicalProjectIDs(_ values:[UUID],_ maximum:Int)->Bool {
    let strings=values.map{$0.uuidString.lowercased()}
    return values.count<=maximum && strings==Array(Set(strings)).sorted()
}
private func projectTimestamp(_ value:String)->Bool {
    let formatter=ISO8601DateFormatter();formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    if formatter.date(from:value) != nil {return true}
    formatter.formatOptions=[.withInternetDateTime];return formatter.date(from:value) != nil
}

@MainActor struct Boards: View {
    let api: NativeAPI
    let workspace: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible=false
    @State private var boundWorkspace:UUID?
    @State private var epoch=UUID()
    @State private var request:Task<Void,Never>?
    @State private var editingTask:UUID?
    @State private var chosenDependencies=Set<UUID>()
    @State private var unconfirmed=""
    @State private var inFlightChange:String?
    @State private var page: BoardPage?
    @State private var busy = false
    @State private var notice = ""
    @State private var title = ""
    @State private var assignee: UUID?

    @State private var name = ""
    @State private var member = ""
    @State private var due = ""
    @State private var library: [StudioAsset] = []
    @State private var offset = 0
    @State private var confirmation: Pending?

    private struct Pending: Identifiable {
        let id = UUID()
        let project: BoardPage.Project
        let actor,workspace,epoch:UUID
        let message, action: String
        let fields: [String:Any]
    }

    var body: some View {
        Form {
            Button("All projects") { startLoad() }
            if busy { ProgressView() }
            if !notice.isEmpty { Text(notice) }
            if !unconfirmed.isEmpty {
                Text(unconfirmed).font(.caption).textSelection(.enabled)
                if page != nil {Button("Dismiss this local unconfirmed-action notice"){unconfirmed=""}}
            }
            if let page {
                if let members = page.members, let project = page.boards.first {
                    Section(project.name) {
                        Text("Board revision \(project.revision) · Up to \(page.dependency_limit) prerequisites per task. Planning grants no execution permission.").font(.caption)
                        Button("Refresh") { startLoad(project.id) }
                        if let receipt=page.dependency_receipt {
                            DisclosureGroup("Confirmed dependency command") {
                                Text(receipt.id.uuidString).textSelection(.enabled)
                                Text("Task " + receipt.task.uuidString)
                                Text("Accepted revision \(receipt.previous_revision) → \(receipt.revision) · " + (receipt.changed ? "Changed":"Exact no-op"))
                                Text(receipt.created_at)
                                Text(receipt.dependencies.isEmpty ? "No accepted prerequisites":receipt.dependencies.map(\.uuidString).joined(separator:"\n")).textSelection(.enabled)
                                Text(page.reused == true ? "Historical receipt; current tasks below may have changed or been deleted.":"This exact dependency set was accepted. Current readiness is shown below.")
                            }
                        }
                        if project.owner_id == page.actor_id {
                            administration(project, members)
                        }
                        TextField("New task",text:$title)
                        TextField("Optional due date YYYY-MM-DD",text:$due)
                        Picker("Assigned to",selection:$assignee) {
                            ForEach(members,id:\.self) { id in
                                Text(id == page.actor_id ? "Me" : id.uuidString).tag(Optional(id))
                            }
                        }
                        Button("Add task") {
                            if let assignee {
                                var values = ["title":title,"person":assignee.uuidString.lowercased()]
                                if !due.isEmpty { values["due"]=due }
                                change(project, "task", values)
                            }
                        }.disabled(title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || title.count > 200)
                    }
                    Section("Tasks") {
                        ForEach(page.tasks ?? []) { work in
                            VStack(alignment:.leading) {
                                Text(work.title).bold()
                                Text(work.state + " · " + (work.assigned == page.actor_id ? "Me" : work.assigned.uuidString))
                                if let date = work.due { Text("Due " + date) }
                                dependencyState(page,project,work)
                                if work.can_discard || !work.allowed_states.isEmpty {
                                    Menu("Task actions") {
                                        if work.can_discard {Button("Discard task",role:.destructive) {
                                            ask(project,"Discard " + work.title + "?","discard",["item":work.id.uuidString.lowercased()])
                                        }}
                                        ForEach(work.allowed_states,id:\.self) { state in
                                            Button(state) {
                                                ask(project,"Move \(work.title) from \(work.state) to \(state)?\nTask \(work.id.uuidString)","move",["item":work.id.uuidString.lowercased(),"state":state])
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    sharing(page,project)
                } else {
                    TextField("Project name",text:$name)
                    Button("Create project") {
                        startLoad(UUID(),"create",["title":name])
                    }.disabled(!validName)
                    ForEach(page.boards) { project in
                        Button(project.name) { startLoad(project.id) }
                    }
                }
            }
        }.navigationTitle("Projects").disabled(busy || scenePhase != .active).task {boundWorkspace=workspace;visible=true;startLoad()}
        .onDisappear {visible=false;clearScope();boundWorkspace=nil}
        .onChange(of:scenePhase){_,phase in if phase != .active {clearScope()} else {notice="Reload projects to inspect current state."}}
        .onChange(of:workspace){_,value in clearScope();boundWorkspace=value;unconfirmed="";if visible && scenePhase == .active {startLoad()}}
        .alert(item:$confirmation){ request in
            Alert(title:Text(request.project.name),message:Text(request.message),
                  primaryButton:.default(Text("Confirm")){
                    guard visible,scenePhase == .active,request.workspace==workspace,request.epoch==epoch,page?.actor_id==request.actor,
                          page?.boards.first?.id==request.project.id,page?.boards.first?.revision==request.project.revision else {return}
                    change(request.project,request.action,request.fields)
                  },secondaryButton:.cancel())
        }
    }

    private var validName: Bool {
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.count <= 80
    }

    private func ask(_ project: BoardPage.Project,_ message:String,_ action:String,_ fields:[String:Any]) {
        guard visible,scenePhase == .active,!busy,let actor=page?.actor_id,page?.boards.first?.id==project.id,page?.boards.first?.revision==project.revision else{return}
        confirmation=Pending(project:project,actor:actor,workspace:workspace,epoch:epoch,
            message:"Actor \(actor.uuidString)\nWorkspace \(workspace.uuidString)\nBoard \(project.id.uuidString) · revision \(project.revision)\n\n"+message,action:action,fields:fields)
    }

    private func taskLabel(_ page:BoardPage,_ id:UUID)->String {
        guard let task=page.tasks?.first(where:{$0.id==id}) else {return "Unavailable prerequisite · " + id.uuidString}
        return task.title + " · " + task.state + " · " + id.uuidString
    }

    @ViewBuilder private func dependencyState(_ page:BoardPage,_ project:BoardPage.Project,_ work:BoardPage.Work)->some View {
        Text("Dependency readiness: " + work.readiness)
        if let reason=work.dependency_reason {
            Text(reason=="dependencies_incomplete" ? "Prerequisites are incomplete":reason=="dependency_unavailable" ? "A prerequisite or ancestor is unavailable":"The backend reported a dependency cycle")
        }
        if !work.dependencies.isEmpty {
            DisclosureGroup("Direct prerequisites (\(work.dependencies.count))") {
                ForEach(work.dependencies,id:\.self){id in Text(taskLabel(page,id)).textSelection(.enabled)}
            }
        } else {Text("No direct prerequisites.").font(.caption)}
        if !work.blocked_by.isEmpty {
            DisclosureGroup("Blocking prerequisites") {ForEach(work.blocked_by,id:\.self){id in Text(taskLabel(page,id)).textSelection(.enabled)}}
        }
        if !work.missing_dependencies.isEmpty {Text("Missing prerequisite identities remain blocked until explicitly reviewed and removed.").font(.caption)}
        if !work.dependents.isEmpty {
            DisclosureGroup("Direct dependent tasks") {ForEach(work.dependents,id:\.self){id in Text(taskLabel(page,id)).textSelection(.enabled)}}
        }
        if !work.reopen_blocked_by.isEmpty {
            DisclosureGroup("Active or completed descendants blocking changes") {ForEach(work.reopen_blocked_by,id:\.self){id in Text(taskLabel(page,id)).textSelection(.enabled)}}
        }
        if work.allowed_states.isEmpty {Text("No state transition is currently permitted by the backend.").font(.caption)}
        if work.can_edit_dependencies {
            Button(editingTask==work.id ? "Close prerequisite editor":"Edit prerequisites") {
                confirmation=nil
                if editingTask==work.id {editingTask=nil;chosenDependencies=[]}
                else {editingTask=work.id;chosenDependencies=Set(work.dependencies)}
            }
            if editingTask==work.id {
                let known=Set((page.tasks ?? []).map(\.id))
                let choices=known.union(work.dependencies).subtracting([work.id]).sorted{$0.uuidString<$1.uuidString}
                Text("\(chosenDependencies.count) of \(page.dependency_limit) direct prerequisites selected")
                ForEach(choices,id:\.self){id in
                    Toggle(isOn:Binding(get:{chosenDependencies.contains(id)},set:{selected in
                        confirmation=nil
                        if selected {chosenDependencies.insert(id)} else {chosenDependencies.remove(id)}
                    })) {Text(taskLabel(page,id))}
                    .disabled(!chosenDependencies.contains(id) && (!known.contains(id) || chosenDependencies.count>=page.dependency_limit))
                }
                Button("Review this exact prerequisite set") {
                    let chosen=chosenDependencies.sorted{$0.uuidString<$1.uuidString}
                    guard chosen.count<=page.dependency_limit,Set(chosen).isSubset(of:known) else {
                        notice="Remove unavailable prerequisite identities explicitly before submitting a replacement set.";return
                    }
                    let command=UUID()
                    let before=work.dependencies.map{taskLabel(page,$0)}.joined(separator:"\n")
                    let after=chosen.map{taskLabel(page,$0)}.joined(separator:"\n")
                    ask(project,"Dependency command \(command.uuidString)\nTask \(work.title) · \(work.id.uuidString)\nCurrent prerequisites:\n\(before.isEmpty ? "None":before)\nReviewed replacement:\n\(after.isEmpty ? "None":after)\nThis records planning dependencies only; no execution is authorized.","set_dependencies",
                        ["item":work.id.uuidString.lowercased(),"command_id":command.uuidString.lowercased(),"dependencies":chosen.map{$0.uuidString.lowercased()},"consent":true])
                }
            }
        }
    }

    @ViewBuilder private func administration(_ project:BoardPage.Project,_ people:[UUID]) -> some View {
        DisclosureGroup("Manage project") {
            TextField("Project name",text:$name)
            Button("Rename") { change(project,"rename",["title":name]) }.disabled(!validName)
            TextField("Workspace member UUID",text:$member)
            Button("Add member") {
                if let id=UUID(uuidString:member) {
                    ask(project,"Give " + member + " access to tasks and all shared versions?","add",["person":id.uuidString.lowercased()])
                }
            }.disabled(UUID(uuidString:member)==nil)
            ForEach(people.filter{$0 != project.owner_id},id:\.self){ id in
                Button("Remove " + id.uuidString, role:.destructive){
                    ask(project,"Remove this member and their shared versions? Their tasks return to you.","remove",["person":id.uuidString.lowercased()])
                }
            }
            Button("Delete project",role:.destructive){
                ask(project,"Delete this board, tasks and sharing links? Your private versions remain.","delete",[:])
            }
        }.buttonStyle(.borderless)
    }

    @ViewBuilder private func sharing(_ page:BoardPage,_ project:BoardPage.Project) -> some View {
        Section("My private versions") {
            Button("Browse latest") { browse(page,0) }
            ForEach(library,id:\.key) { row in
                DisclosureGroup(row.project + " / " + row.title + " · v" + String(row.revision)) {
                    Text(row.content.studio)
                    Text(verbatim:row.content.text).textSelection(.enabled)
                    Button("Share this version") {
                        ask(project,"Share this saved version, title and label with current and future members of " + project.name + "? Copies may persist.","share",
                            ["item":row.id.uuidString.lowercased(),"version":row.revision,"consent":true])
                    }
                }
            }
            if offset>0 { Button("Previous") { browse(page,offset-30) } }
            if library.count==30 && offset<30000 { Button("Next") { browse(page,offset+30) } }
        }
        Section("Shared versions") {
            ForEach(page.artifacts ?? [],id:\.boardKey) { row in
                let proposals=(page.edits ?? []).filter{$0.artifact==row.id && $0.author==row.actor_id && $0.version==row.revision}
                DisclosureGroup(row.title + " · v" + String(row.revision)) {
                    Text(row.content.studio + " · " + row.actor_id.uuidString)
                    Text(verbatim:row.content.text).textSelection(.enabled)
                    if row.actor_id != page.actor_id && proposals.isEmpty {
                        Suggestion(text:row.content.text) { replacement in
                            ask(project,"Send this replacement to the author? They may share it on the board.","propose",
                                ["item":row.id.uuidString.lowercased(),"person":row.actor_id.uuidString.lowercased(),
                                 "version":row.revision,"replacement":replacement,"consent":true])
                        }.id(row.boardKey)
                    }
                    ForEach(proposals){ edit in
                        Text("Proposed by " + edit.proposer.uuidString)
                        Text(verbatim:edit.replacement).textSelection(.enabled)
                        if edit.author==page.actor_id {
                            Button("Accept and publish") {
                                ask(project,"Save this as your next private version and publish to the board? Other proposals close.","accept",
                                    ["item":edit.id.uuidString.lowercased(),"consent":true])
                            }
                        }
                        Button(edit.author==page.actor_id ? "Reject proposal":"Withdraw proposal"){
                            change(project,"dismiss",["item":edit.id.uuidString.lowercased(),"consent":true])
                        }
                    }
                    if page.actor_id==row.actor_id || page.actor_id==project.owner_id {
                        Button("Withdraw shared version"){
                            ask(project,"Remove this shared link? Existing copies may remain.","withdraw",
                                ["item":row.id.uuidString.lowercased(),"person":row.actor_id.uuidString.lowercased()])
                        }
                    }
                }.buttonStyle(.borderless)
            }
        }
    }

    private func browse(_ page:BoardPage,_ start:Int){
        guard !busy,request==nil,visible,scenePhase == .active,boundWorkspace==workspace else { return }
        let ticket=UUID(),selected=workspace
        epoch=ticket;busy=true;notice="";library=[];confirmation=nil
        request=Task { @MainActor in
            defer {if epoch==ticket {busy=false;request=nil}}
            do {
                try Task.checkCancellation()
                let data=try await api.artifactRequest(workspace:selected,actor:page.actor_id,values:["operation":"browse","offset":start])
                try Task.checkCancellation()
                guard visible,scenePhase == .active,boundWorkspace==selected,epoch==ticket else{return}
                let rows=try JSONDecoder().decode([StudioAsset].self,from:data)
                guard rows.count<=30,rows.allSatisfy({$0.actor_id==page.actor_id && $0.workspace_id==selected && $0.kind=="artifact"})
                    else { throw APIError.invalidResponse }
                library=rows;offset=start
                if rows.isEmpty { notice="No more saved versions." }
            } catch {if epoch==ticket && visible && boundWorkspace==selected {notice="Private library unavailable."}}
        }
    }

    private func change(_ project: BoardPage.Project, _ action:String, _ fields:[String:Any]) {
        guard page?.boards.first?.id==project.id,page?.boards.first?.revision==project.revision else{return}
        var command = fields
        command["revision"] = project.revision
        startLoad(project.id, action, command)
    }

    @MainActor private func startLoad(_ board:UUID?=nil,_ action:String="read",_ fields:[String:Any]=[:]){
        guard !busy,request==nil,visible,scenePhase == .active,boundWorkspace==workspace else{return}
        request=Task {await load(board,action,fields)}
    }

    @MainActor private func clearScope(){
        if let change=inFlightChange {unconfirmed="Outcome unconfirmed: "+change+". Reload current board state before another decision. No mutation was retried."}
        epoch=UUID();request?.cancel();request=nil;inFlightChange=nil;busy=false
        page=nil;library=[];offset=0;confirmation=nil;editingTask=nil;chosenDependencies=[]
        title="";name="";member="";due="";assignee=nil;notice="Private project content and pending confirmations were cleared."
    }

    @MainActor private func load(_ board: UUID? = nil, _ action: String = "read", _ fields:[String:Any] = [:]) async {
        guard !Task.isCancelled,!busy,visible,scenePhase == .active,boundWorkspace==workspace else { return }
        let ticket=UUID(),selected=workspace,operation=board == nil ? "list":action
        let mutation = !["list","read"].contains(operation)
        epoch=ticket;busy = true; notice = ""
        let before=page,identity = page?.actor_id
        inFlightChange=mutation ? operation+" · board "+(board?.uuidString ?? "")+(fields["command_id"].map{" · command \($0)"} ?? "") : nil
        page = nil; library=[]; offset=0; confirmation=nil;editingTask=nil;chosenDependencies=[]
        defer {if epoch==ticket {busy = false;request=nil;inFlightChange=nil}}
        do {
            var command = fields
            command["operation"] = "board"
            command["action"] = operation
            command["board"] = board?.uuidString.lowercased()
            let actor: UUID
            if let identity { actor = identity } else { actor = try await api.approvalIdentity() }
            try Task.checkCancellation()
            guard visible,scenePhase == .active,boundWorkspace==selected,epoch==ticket else{return}
            let data = try await api.artifactRequest(workspace:selected,actor:actor,values:command)
            try Task.checkCancellation()
            guard visible,scenePhase == .active,boundWorkspace==selected,epoch==ticket else{return}
            let result = try JSONDecoder().decode(BoardPage.self,from:data)
            try result.validate(selected,actor,action=="delete" ? nil:board,command,before)
            member="";due="";name=result.members == nil ? "" : (result.boards.first?.name ?? "")
            title = ""; assignee = actor; page = result
            if operation=="set_dependencies" {notice="Exact dependency command receipt confirmed. The displayed board is current server state, which may differ from a retained historical receipt."}
            else if result.boards.isEmpty { notice = "No shared projects." }
        } catch {
            if epoch==ticket && visible && boundWorkspace==selected {
                if let change=inFlightChange {unconfirmed="Outcome unconfirmed: "+change+". Read current state before another decision. No mutation was retried."}
                notice = "Project unavailable or change unconfirmed. Reload all projects."
            }
        }
    }
}

private extension StudioAsset {
    var boardKey: String { actor_id.uuidString + key }
}

private struct Suggestion: View {
    @State var text:String
    let send:(String)->Void
    var body:some View {
        DisclosureGroup("Suggest changes") {
            TextField("Proposed replacement",text:$text,axis:.vertical).lineLimit(4...14)
            Button("Propose revision"){ send(text) }
                .disabled(text.utf8.count>12000 || text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }
}

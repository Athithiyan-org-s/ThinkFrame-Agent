import SwiftUI
import UniformTypeIdentifiers

private struct AuditActivityFile:FileDocument {
    static var readableContentTypes:[UTType]{[.json]}
    let data:Data
    init(data:Data){self.data=data}
    init(configuration:ReadConfiguration)throws {
        guard let data=configuration.file.regularFileContents,data.count<=262144 else{throw APIError.invalidResponse};self.data=data
    }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper {FileWrapper(regularFileWithContents:data)}
}
struct AuditActivityView:View {
    @Environment(\.scenePhase) private var scenePhase
    let api:NativeAPI
    let membership:Membership
    @State private var actor:UUID?
    @State private var scope="workspace"
    @State private var currentOnly=true
    @State private var start=auditTimestamp(Date().addingTimeInterval(-7*86400))
    @State private var end=auditTimestamp(Date())
    @State private var category=""
    @State private var limit=25
    @State private var report:NativeAuditPage?
    @State private var before:AuditCursor?
    @State private var stack:[AuditCursor?]=[]
    @State private var busy=false
    @State private var notice=""
    @State private var exportConsent=false
    @State private var output:AuditActivityFile?
    @State private var exporting=false
    @State private var epoch=UUID()
    @State private var request:Task<Void,Never>?

    var body:some View {
        Form {
            Section("Authorized audit activity") {
                Text("Read content-free workspace or organization audit events. Current owner or administrator access is checked for every page. These controls never change access or authorize execution.")
                Picker("Audit scope",selection:$scope){
                    Text("This workspace").tag("workspace")
                    if membership.workspaces?.organization_id != nil {Text("Organization activity").tag("organization")}
                }
                if scope=="organization" {
                    Group {
                        Toggle("Restrict organization activity to this workspace",isOn:$currentOnly)
                        Text("Otherwise, include only current owner/admin workspaces in this organization, up to 100. Other workspaces remain outside the returned scope.").font(.caption)
                        TextField("From timestamp, inclusive, with timezone",text:$start).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("To timestamp, exclusive, with timezone",text:$end).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Text("Use a range of at most 31 days.").font(.caption)
                    }
                }
                TextField("Optional exact event category prefix",text:$category).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("A category such as workspace or graph matches workspace.* or graph.* events.").font(.caption)
                Picker("Events per page",selection:$limit){ForEach([25,50,100],id:\.self){Text(String($0)).tag($0)}}
                Button("Read new first page"){read()}
                if busy{ProgressView()}
                Text(notice).textSelection(.enabled)
            }
            if let report {
                Section("Confirmed read scope") {
                    Text("Actor "+report.actor_id.uuidString+" · Anchor workspace "+report.workspace_id.uuidString).textSelection(.enabled)
                    Text("These identities describe the authenticated read context. They are not an execution receipt or a new authorization grant.").font(.caption)
                    ForEach(report.scope_workspaces,id:\.self){Text("Visible workspace "+$0.uuidString).font(.caption).textSelection(.enabled)}
                }
                Section("Event page") {
                    Text("At most \(report.command.limit) events. No audit payloads, invitation addresses, prompts or credentials are requested.").font(.caption)
                    if report.page.events.isEmpty {Text("No visible events match this query. An empty page does not establish that no historical activity exists.")}
                    ForEach(report.page.events){event in
                        DisclosureGroup(event.event_type+" · "+event.created_at){
                            Text("Event "+event.id.uuidString).textSelection(.enabled)
                            Text("Workspace "+event.workspace_id.uuidString).textSelection(.enabled)
                            Text("Actor "+(event.actor_user_id?.uuidString ?? "not recorded")).textSelection(.enabled)
                        }
                    }
                }
                Section("Precise pagination") {
                    if !stack.isEmpty {Button("Newer page"){read(cursor:stack.last ?? nil,history:Array(stack.dropLast()))}}
                    if let next=report.page.next_cursor {Button("Older page"){read(cursor:next,history:stack+[before])}}
                    Button("Refresh this exact page"){read(cursor:before,history:stack)}
                }
                Section("Private local export") {
                    Toggle("Save this displayed event page locally",isOn:$exportConsent)
                    Text("The export contains actor and workspace identifiers. It is one bounded page, not a complete audit archive. Scope and page contents are read again before opening the save flow.").font(.caption)
                    Button("Recheck scope and export displayed JSON"){read(cursor:before,history:stack,forExport:true)}.disabled(!exportConsent)
                }
            }
        }.navigationTitle("Audit activity").disabled(busy||scenePhase != .active)
        .task(id:membership.id){invalidate();actor=nil;read()}
        .onDisappear{invalidate();actor=nil}
        .onChange(of:membership.role){_,_ in invalidate()}.onChange(of:membership.workspaces?.organization_id){_,_ in invalidate()}
        .onChange(of:scenePhase){_,phase in if phase != .active{invalidate()}}
        .onChange(of:scope){_,_ in filtersChanged()}.onChange(of:currentOnly){_,_ in filtersChanged()}
        .onChange(of:start){_,_ in filtersChanged()}.onChange(of:end){_,_ in filtersChanged()}
        .onChange(of:category){_,_ in filtersChanged()}.onChange(of:limit){_,_ in filtersChanged()}
        .fileExporter(isPresented:$exporting,document:output,contentType:.json,defaultFilename:"thinkframe-audit-page.json"){result in
            output=nil;exportConsent=false
            switch result {case .success:notice="The authorized audit page was saved through the local file flow.";case .failure:notice="Local export was not confirmed. Read the current page before exporting again."}
        }
    }
    private func invalidate(){request?.cancel();request=nil;epoch=UUID();busy=false;report=nil;before=nil;stack=[];exportConsent=false;output=nil;exporting=false}
    private func filtersChanged(){invalidate();notice="Filters changed. Read a new first page before paging or exporting."}
    private func command(_ cursor:AuditCursor?)->AuditCommand {
        AuditCommand(scope:scope,organization_id:scope=="organization" ? membership.workspaces?.organization_id:nil,
            selected_workspace_id:scope=="organization"&&currentOnly ? membership.id:nil,
            from_created_at:scope=="organization" ? start:nil,to_created_at:scope=="organization" ? end:nil,
            category:!category.isEmpty ? category:nil,limit:limit,
            before_created_at:cursor?.created_at,before_id:cursor?.id)
    }
    private func read(cursor:AuditCursor?=nil,history:[AuditCursor?]=[],forExport:Bool=false){
        guard !busy,scenePhase == .active,["owner","admin"].contains(membership.role) else{return}
        let previous=report,query=forExport ? report?.command:command(cursor)
        guard let query,!forExport||exportConsent else{return}
        do{try query.validate(workspace:membership.id)}catch{notice="Use an exact time range of at most 31 days with timezones and a valid optional category prefix.";return}
        let token=epoch,expectedActor=actor
        busy=true;exportConsent=false;output=nil
        notice=forExport ? "Rechecking current actor, authorized scope and the displayed page before local export…":"Reading authorized audit activity…"
        request=Task { @MainActor in
            defer{if epoch==token{busy=false;request=nil}}
            do{
                let identity=try await api.approvalIdentity()
                guard epoch==token,!Task.isCancelled,expectedActor==nil||expectedActor==identity else{throw APIError.denied}
                let value=try await api.auditActivity(workspace:membership.id,actor:identity,command:query)
                guard epoch==token,!Task.isCancelled,try await api.approvalIdentity()==identity else{throw APIError.denied}
                guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                actor=identity;report=value
                if !forExport {before=cursor;stack=history}
                if forExport {
                    guard let previous,previous.samePage(value) else{notice="The current scope or page changed. Review the refreshed page, then explicitly export it again.";return}
                    output=AuditActivityFile(data:try value.export());exporting=true
                    notice="Current access and the displayed page were confirmed. Choose a local destination for this private JSON page."
                }else{notice="Authorized content-free audit page loaded. Event timestamps and workspace IDs remain separate from model execution progress."}
            }catch{if epoch==token{report=nil;output=nil;exporting=false;notice="Audit activity is unavailable, disabled or no longer authorized for this session. Read a new first page after checking access."}}
        }
    }
}

import SwiftUI

struct KnowledgeLifecycleView:View {
    @Environment(\.scenePhase) private var scenePhase
    let api:NativeAPI
    let workspace:UUID
    var initialKind:String?=nil
    var initialID:UUID?=nil
    var initialOrdinal:Int?=nil
    @State private var actor:UUID?
    @State private var report:KnowledgeLifecycleReport?
    @State private var kind="document"
    @State private var identifier=""
    @State private var ordinal="0"
    @State private var expiry=""
    @State private var before:KnowledgeLifecycleCursor?
    @State private var pages:[KnowledgeLifecycleCursor?]=[]
    @State private var review:Review?
    @State private var consent=false
    @State private var recovery:Recovery?
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()
    @State private var request:Task<Void,Never>?
    private struct Review {let source:KnowledgeLifecycleSource;let command:[String:Any]}
    private struct Recovery {let kind:String;let id,command:UUID}

    var body:some View {
        Form {
            Section("Source lifecycle") {
                Text("Read retained source metadata, exact document citations and caller-scoped history. Retention and deletion remain available under backend membership policy when new ingestion is disabled.")
                Button("Read first page"){pages=[];before=nil;send(["action":"list","consent":false])}
                Picker("Known source kind",selection:$kind){Text("Document").tag("document");Text("Memory").tag("memory")}
                TextField("Known source UUID",text:$identifier).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Read exact source"){if let id=UUID(uuidString:identifier){read(kind,id)}}.disabled(UUID(uuidString:identifier)==nil)
                if busy {ProgressView()}
                Text(notice).textSelection(.enabled)
                if let actor {Text("Actor "+actor.uuidString+" · Workspace "+workspace.uuidString).font(.caption).textSelection(.enabled)}
            }
            if let recovery {
                Section("Unconfirmed change") {
                    Text("Command "+recovery.command.uuidString+" · "+recovery.kind+" "+recovery.id.uuidString).textSelection(.enabled)
                    Text("Read current source metadata or recent command history before another change. This request is not retried automatically.")
                    Button("Read affected source"){read(recovery.kind,recovery.id)}
                    Button("Read recent command history"){before=nil;pages=[];send(["action":"list","consent":false])}
                }
            }
            if let report {
                if report.action=="list" {
                    Section("Retained sources") {
                        Text("At most 50 sources per page, newest first. Expired sources provide metadata only.")
                        if report.sources.isEmpty {Text("No visible retained sources on this page.")}
                        ForEach(report.sources){source in
                            Text(source.label+" · "+source.source_kind+" · "+source.state)
                            Text(source.source_id.uuidString+" · expires "+source.expires_at).font(.caption).textSelection(.enabled)
                            Button("Read metadata and lifecycle"){read(source.source_kind,source.source_id)}
                        }
                        if !pages.isEmpty {Button("Previous page"){before=pages.removeLast();list()}}
                        if let next=report.next_cursor {Button("Older sources"){pages.append(before);before=next;list()}}
                    }
                }
                if let source=report.source {
                    Section("Current source") {
                        Text(source.label+" · "+source.source_kind+" · "+source.state).textSelection(.enabled)
                        Text("Source "+source.source_id.uuidString+" · Author "+source.author_id.uuidString).font(.caption).textSelection(.enabled)
                        Text("Revision \(source.lifecycle_revision) · "+source.visibility+" · \(source.chunk_count) chunks")
                        Text("Source SHA-256 "+source.source_digest).font(.caption).textSelection(.enabled)
                        Text("Created "+source.created_at+" · Expires "+source.expires_at)
                        Text("Retention ceiling "+source.retention_ceiling+" · 90 days from creation")
                        if source.state=="expired" {Text("Expired content cannot be cited or retained again. Metadata and an authorized deletion request remain available.")}
                        Button("Read current source again"){read(source.source_kind,source.source_id)}
                    }
                    if source.source_kind=="document"&&source.state=="live" {
                        Section("Exact retained citation") {
                            TextField("Chunk ordinal (zero based)",text:$ordinal)
                            Button("Read and verify this exact chunk"){
                                if let index=Int(ordinal){send(["action":"citation","source_kind":"document","source_id":source.source_id.uuidString.lowercased(),"ordinal":index,"consent":false])}
                            }.disabled(!(Int(ordinal).map{(0..<source.chunk_count).contains($0)} ?? false))
                            Text("Offsets count Unicode codepoints in the immutable normalized document. Reading a citation does not authorize model inference or hosted context transfer.").font(.caption)
                        }
                    }
                    if source.editable&&recovery==nil {
                        Section("Review a source change") {
                            if source.state=="live" {
                                TextField("New expiry with timezone",text:$expiry).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button("Review retention change"){prepare(source,"retention")}
                            }
                            Button("Review permanent original deletion",role:.destructive){prepare(source,"forget")}
                            Text("The original source and approved historical copies have separate retention. Original deletion does not erase independently retained model or provider outputs.").font(.caption)
                        }
                    }
                }else if report.action != "list" {Section("Current source"){Text("No current source is returned. Any receipt below describes the accepted historical command, not an available source.")}}
                if let citation=report.citation {
                    Section("Verified citation bytes") {
                        Text(citation.content).textSelection(.enabled)
                        Text("Chunk \(citation.ordinal) · Unicode codepoints \(citation.start_character)..<\(citation.end_character)")
                        Text("Document revision "+citation.revision+" · Content SHA-256 "+citation.content_digest).font(.caption).textSelection(.enabled)
                        Text("Retained until "+citation.expires_at)
                    }
                }
                if let receipt=report.receipt {
                    Section("Confirmed historical receipt") {
                        Text(report.reused ? "The server returned the original receipt for this command ID.":"The server confirmed this exact command.")
                        Text(knowledgeLifecycleJSON(receipt)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Section("Recent caller history") {
                    Text("Latest 50 content-free lifecycle receipts for this actor and workspace. This bounded history is not a complete archive.")
                    ForEach(report.history){receipt in
                        DisclosureGroup(receipt.action+" · "+receipt.source_kind+" · "+receipt.created_at){
                            Text(knowledgeLifecycleJSON(receipt)).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            if let review {
                Section("Confirm exact source change") {
                    Text("Actor "+(actor?.uuidString ?? "Unavailable")+" · Workspace "+workspace.uuidString)
                    Text(review.source.label+" · "+review.source.source_id.uuidString+" · Revision \(review.source.lifecycle_revision)")
                    Text("Source SHA-256 "+review.source.source_digest+" · Previous expiry "+review.source.expires_at).font(.caption).textSelection(.enabled)
                    Text(review.command["action"] as? String=="retention" ? "Set retention to "+(review.command["expires_at"] as? String ?? "") : "Permanently delete this original document or memory and its source payload.")
                    Toggle("I confirm this exact source, revision and change",isOn:$consent)
                    Button("Confirm reviewed change"){send(review.command)}.disabled(!consent||recovery != nil)
                    Button("Keep current source",role:.cancel){self.review=nil;consent=false}
                }
            }
        }.navigationTitle("Knowledge lifecycle").disabled(busy||scenePhase != .active)
        .task(id:workspace){
            stop(clear:true)
            if let initialKind,let initialID {
                kind=initialKind;identifier=initialID.uuidString.lowercased();ordinal=String(initialOrdinal ?? 0)
                if let initialOrdinal {send(["action":"citation","source_kind":initialKind,"source_id":identifier,"ordinal":initialOrdinal,"consent":false])}
                else{read(initialKind,initialID)}
            }else{list()}
        }
        .onDisappear{stop(clear:true)}
        .onChange(of:scenePhase){_,phase in if phase != .active{stop(clear:false)}}
    }
    private func stop(clear:Bool){
        request?.cancel();request=nil;epoch=UUID();busy=false;review=nil;consent=false
        if clear{actor=nil;report=nil;recovery=nil;pages=[];before=nil;notice=""}
        else {report=nil;notice=recovery==nil ? "Read source metadata again after returning to the app.":"A source change remains unconfirmed. Read current metadata or recent history."}
    }
    private func list(){var command:[String:Any]=["action":"list","consent":false];if let before{command["before"]=before.payload};send(command)}
    private func read(_ kind:String,_ id:UUID){send(["action":"read","source_kind":kind,"source_id":id.uuidString.lowercased(),"consent":false])}
    private func prepare(_ source:KnowledgeLifecycleSource,_ action:String){
        guard !busy,actor != nil,source.editable,recovery==nil,source.lifecycle_revision<2147483647 else{return}
        var command:[String:Any]=["action":action,"source_kind":source.source_kind,"source_id":source.source_id.uuidString.lowercased(),
            "source_digest":source.source_digest,"expected_revision":source.lifecycle_revision,"command_id":UUID().uuidString.lowercased(),"consent":true]
        if action=="retention" {
            guard source.state=="live",expiry.range(of:"\\.[0-9]{7,}",options:.regularExpression)==nil,
                  let proposed=knowledgeLifecycleTime(expiry),let ceiling=knowledgeLifecycleTime(source.retention_ceiling),
                  let current=knowledgeLifecycleTime(source.expires_at),proposed>Date(),proposed<=ceiling,proposed != current else{
                notice="Choose a different future expiry with its timezone, within this source's reported retention ceiling.";return
            }
            command["expires_at"]=expiry
        }
        review=Review(source:source,command:command);consent=false
    }
    private func send(_ command:[String:Any]){
        guard !busy,scenePhase == .active,let action=command["action"] as? String else{return}
        let mutation=["retention","forget"].contains(action)
        if mutation {guard consent,review?.command["command_id"] as? String==command["command_id"] as? String,recovery==nil else{return}}
        let token=epoch,expectedActor=actor,oldRecovery=recovery
        if mutation,let kind=command["source_kind"] as? String,let id=(command["source_id"] as? String).flatMap(UUID.init(uuidString:)),
           let commandID=(command["command_id"] as? String).flatMap(UUID.init(uuidString:)){recovery=Recovery(kind:kind,id:id,command:commandID)}
        busy=true;review=nil;consent=false;notice="Reading authoritative source metadata and receipts…"
        request=Task { @MainActor in
            defer{if epoch==token{busy=false;request=nil}}
            do {
                let identity=try await api.approvalIdentity()
                guard epoch==token,!Task.isCancelled,expectedActor==nil||expectedActor==identity else{throw APIError.denied}
                let data=try await api.templateCommand(workspace,identity,"knowledgeLifecycle",command)
                guard epoch==token,!Task.isCancelled,try await api.approvalIdentity()==identity else{throw APIError.denied}
                guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                let value=try KnowledgeLifecycleReport.confirmed(data,workspace:workspace,actor:identity,command:command)
                actor=identity;report=value
                if let source=value.source{kind=source.source_kind;identifier=source.source_id.uuidString.lowercased();expiry=source.expires_at}
                if mutation || (action=="read"&&value.source_id==oldRecovery?.id&&value.source_kind==oldRecovery?.kind) || value.history.contains(where:{$0.command_id==oldRecovery?.command}){recovery=nil}
                notice=mutation ? "Exact command receipt confirmed. The displayed source is the server's current state; a later change may differ from that receipt.":"Current source metadata and retained evidence loaded. No execution or hosted transfer was authorized."
            }catch{if epoch==token{
                report=nil;notice=mutation ? "Change outcome unconfirmed. Read current source metadata or the recent command history before another change. No mutation was retried.":"Source data is unavailable, expired, deleted or the session changed. Read the current list or a known source again."
            }}
        }
    }
}

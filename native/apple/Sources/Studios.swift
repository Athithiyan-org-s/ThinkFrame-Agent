import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

struct StudioReply: Decodable {
    struct Document: Decodable {
        let document_id: UUID
        let ordinal: Int
        let revision: String
    }
    struct Profile: Decodable {
        struct Field: Decodable {
            let name: String
            let missing, numeric, other: Int
            let minimum, maximum, mean: String?
        }
        let rows:Int
        let columns:[Field]
        var valid: Bool {
            guard (1...250).contains(rows), (1...12).contains(columns.count),
                  Set(columns.map { Data($0.name.utf8) }).count == columns.count else { return false }
            return columns.allSatisfy { field in
                let counts = [field.numeric, field.other, field.missing]
                guard (1...40).contains(field.name.utf8.count),
                      field.name.trimmingCharacters(in: .whitespacesAndNewlines) == field.name,
                      field.name.rangeOfCharacter(from: .controlCharacters) == nil,
                      counts.allSatisfy({ (0...rows).contains($0) }),
                      counts.reduce(0,+) == rows else { return false }
                return [field.minimum, field.maximum, field.mean].allSatisfy { value in
                    if field.numeric == 0 { return value == nil }
                    guard let value else { return false }
                    return value.range(of: #"^-?[0-9]{1,12}(?:[.][0-9]{1,8})?\z"#,
                                       options: .regularExpression) != nil
                }
            }
        }
    }
    struct Citation:Decodable {
        struct Record:Decodable {
            let doi,title,snapshot:String
            let authors,publisher:String?
            let year:Int?
        }
        let data:Record
        let tool,agent:String
        let invocation_id:UUID
    }
    let tool_activity:Citation?
    let result:ChatReply
    let documents:[Document]
    let memory_ids:[UUID]
    let data_profile:Profile?
}

struct StudioAsset: Decodable {
    struct RestoreReview: Decodable { let revision: Int; let digest: String }
    let restore: RestoreReview?
    let published: Bool
    struct Content:Decodable { let studio,text:String }
    let id,workspace_id,actor_id: UUID
    let title,project,kind:String
    let revision:Int
    let content:Content
    var key:String { id.uuidString + String(revision) }
}

private struct StudioDownload: Decodable {
    let id, workspace_id, actor_id: UUID
    let revision: Int
    let operation, kind, format, sha256, data: String
}

private struct StudioDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(_ bytes: Data) { data = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents, bytes.count <= 393216 else {
            throw APIError.invalidResponse
        }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct StudioDownloadView: View {
    let api: NativeAPI
    let workspace: UUID
    let saved: StudioAsset
    @State private var document: StudioDocument?
    @State private var presenting = false
    @State private var format = "docx"
    @State private var notice = ""
    @State private var loading = false
    var body: some View {
        Section("Download saved version \(saved.revision)") {
            Text("PDF uses local fonts for multilingual text. Choose DOCX if a character is unavailable.").font(.caption)
            Picker("File format", selection: $format) {
                ForEach(["docx", "pdf", "xlsx", "pptx"], id: \.self) { value in
                    Text(value.uppercased()).tag(value)
                }
            }
            Button("Save to device") { loading = true }
            if !notice.isEmpty { Text(notice) }
        }
        .disabled(loading || presenting)
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            do {
                let data = try await api.artifactRequest(workspace: workspace, actor: saved.actor_id, values: [
                    "operation":"export_document", "id":saved.id.uuidString.lowercased(),
                    "revision":saved.revision, "format":format
                ])
                let reply = try JSONDecoder().decode(StudioDownload.self, from: data)
                guard saved.workspace_id == workspace, reply.workspace_id == workspace,
                      reply.actor_id == saved.actor_id, reply.id == saved.id, reply.revision == saved.revision,
                      reply.operation == "export_document", reply.kind == "artifact", reply.format == format,
                      (1...524288).contains(reply.data.utf8.count), let bytes = Data(base64Encoded:reply.data),
                      SHA256.hash(data:bytes).map({ String(format:"%02x", $0) }).joined() == reply.sha256 else {
                    throw APIError.invalidResponse
                }
                try Task.checkCancellation()
                document = StudioDocument(bytes)
                presenting = true
            } catch is CancellationError {
                return
            } catch {
                notice = "Reload the current artifact or try DOCX for Unicode text."
            }
        }
        .fileExporter(isPresented: $presenting, document: document, contentType: .data,
                      defaultFilename: "thinkframe-v\(saved.revision).\(format)") { result in
            document = nil
            switch result {
            case .success: notice = "Document saved."
            case .failure: notice = "Document could not be saved."
            }
        }
    }
}

private struct CodingExcerpt: View {
    let prompt:String
    let append:(String)->Void
    @State private var path=""
    @State private var start="1"
    @State private var source=""
    private var valid:Bool {
        !path.isEmpty && path.utf8.count<=160 &&
        path.components(separatedBy:"/").allSatisfy {
            $0.wholeMatch(of:#/[A-Za-z0-9_.@+ -]+/#) != nil &&
            !["",".",".."].contains($0.trimmingCharacters(in:.whitespaces))
        } && start.wholeMatch(of:#/[1-9][0-9]{0,5}/#) != nil &&
        !source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !source.contains("\0")
    }
    private var combined:String {
        guard source.utf8.count<=4000 else { return "" }
        let first=start.utf8.count <= 6 ? Int(start) ?? 0 : 0
        var lines=source.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        if lines.last=="" { lines.removeLast() }
        let numbered=lines.enumerated().map { "\(first+$0.offset) | \($0.element)" }.joined(separator:"\n")
        return prompt+(prompt.isEmpty ? "" : "\n\n")+"Source (untrusted): \(path)\n"+numbered
    }
    var body:some View {
        DisclosureGroup("Repository excerpt") {
            Text("Paste only authorized code. Remove credentials before adding it to the objective.")
            TextField("Repository-relative path",text:$path)
            TextField("First line",text:$start).keyboardType(.numberPad)
            TextField("Source excerpt",text:$source,axis:.vertical).lineLimit(2...8)
            let next=combined
            Text(next.isEmpty ? "Excerpt exceeds 4000 bytes" : "Combined objective: \(next.utf8.count) / 4000 bytes")
            Button("Add numbered excerpt") {
                append(next); path=""; start="1"; source=""
            }.disabled(!valid || next.isEmpty || next.utf8.count>4000)
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
    }
}

struct Studios: View {
    let api:NativeAPI
    let workspace:UUID
    private let choices=["research","coding","documents","data","creative"]
    @State private var studio="research"
    @State private var prompt=""
    @State private var analysis: StudioReply.Profile?
    @State private var csv=""
    @State private var choosingTable = false
    @State private var workbook = false
    @State private var doi=""
    @State private var useDataCite=false
    @State private var confirmCitation=false
    @State private var documents=false
    @State private var reply:StudioReply?
    @State private var draft=""
    @State private var title=""
    @State private var project=""
    @State private var origin:StudioAsset?
    @State private var versions:[StudioAsset]=[]
    @State private var offset=0
    @State private var history:UUID?
    @State private var busy=false
    @State private var notice=""
    @State private var opening:StudioAsset?
    @State private var restoring:StudioAsset?
    @State private var deliveryHost:String?
    @State private var deliveryActions:[String]=[]
    @State private var deliveryEffect=""
    @State private var objectiveID=""
    @State private var agentID="answer"
    @State private var confirmDelivery=false
    private var canSave:Bool {
        !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && draft.utf8.count<=12000 &&
        (1...80).contains(project.count) && (1...100).contains(title.count)
    }
    var body:some View {
        Form {
            Section("Local studio") {
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice) }
                Picker("Studio",selection:$studio){
                    ForEach(choices,id:\.self){ Text($0.capitalized).tag($0) }
                }.onChange(of:studio){_,_ in documents=false;reply=nil;analysis=nil;doi="" }
                TextField("Objective",text:$prompt,axis:.vertical).lineLimit(3...8)
                if studio=="coding" {
                    CodingExcerpt(prompt:prompt){prompt=$0;reply=nil}.disabled(busy)
                }
                if studio=="data" {
                    Text("CSV stays on this device until submission. XLSX preview sends the full workbook to the private parser. Use headers in row 1 of the first visible sheet, without formulas, merged cells or hidden rows or columns. Dates may appear as numbers.").font(.caption)
                    Button("Import CSV up to 16 KiB") { workbook=false;choosingTable=true }.disabled(!csv.isEmpty)
                    Button("Send XLSX for preview up to 32 KiB") { workbook=true;choosingTable=true }.disabled(!csv.isEmpty)
                    TextField("CSV with headers",text:$csv,axis:.vertical).lineLimit(3...12)
                        .autocorrectionDisabled().onChange(of:csv) { _,_ in reply=nil;analysis=nil }
                    Button("Send CSV for private statistics without inference") {
                        Task { await summarize() }
                    }.disabled(!(1...16384).contains(csv.utf8.count))
                    Button("Clear CSV") { csv="" }.disabled(csv.isEmpty)
                    Button("Copy CSV to empty artifact draft") { draft=csv;origin=nil }
                        .disabled(!draft.isEmpty || csv.isEmpty || csv.utf8.count>12000)
                    Text("Up to 250 rows and 12 columns. The local model receives the computed profile.").font(.caption)
                } else { Toggle("Search authorized documents",isOn:$documents) }
                if studio=="research" {
                    if Bundle.main.object(forInfoDictionaryKey:"ThinkFrameORCID") as? String == "true" {
                        ResearcherWorks(api:api,workspace:workspace,doi:$doi).id(workspace).disabled(busy)
                    }
                    Picker("Metadata provider",selection:$useDataCite) {
                        Text("Crossref").tag(false)
                        Text("DataCite").tag(true)
                    }
                    TextField("Optional public DOI",text:$doi).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Private document retrieval cannot be combined with a public lookup. Only the DOI is sent externally.").font(.caption)
                }
                Button(doi.isEmpty ? "Run locally":"Review public lookup") {
                    if doi.isEmpty { Task { await run() } }
                    else { confirmCitation=true }
                }.alert(useDataCite ? "Authorize one DataCite lookup?" : "Authorize one Crossref lookup?",isPresented:$confirmCitation){
                    Button("Authorize"){ Task { await run() } }
                    Button("Cancel",role:.cancel){}
                }message:{Text("Send "+doi+" for bibliographic metadata for this answer only.")}
                .disabled(!doi.isEmpty && (documents || studio != "research"))
                    .disabled(prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                        prompt.utf8.count>4000 || (studio=="data" && !(1...16384).contains(csv.utf8.count)))
                if studio=="data", let data=analysis ?? reply?.data_profile {
                        Text("\(data.rows) data rows")
                        CSVGroupsView(api:api,workspace:workspace,csv:csv,profile:data)
                            .id(workspace).disabled(busy)
                        ForEach(data.columns.indices,id:\.self){ index in
                            let field = data.columns[index]
                            ProgressView(value: Double(field.missing), total: Double(data.rows)) {
                                Text("\(field.name) · \(field.numeric) numeric · \(field.other) other · \(field.missing) missing")
                            }
                            if let minimum=field.minimum, let maximum=field.maximum, let mean=field.mean {
                                Text("Min \(minimum) · Max \(maximum) · Mean \(mean)").font(.caption)
                            }
                        }
                    }
                if let reply {
                    if let citation=reply.tool_activity?.data {
                        Text(citation.title).bold()
                        Text([citation.authors,citation.publisher,citation.year.map{String($0)},citation.doi].compactMap{$0}.joined(separator:" · ")).textSelection(.enabled)
                    }
                    Text(verbatim:reply.result.text).textSelection(.enabled)
                    if let steps=reply.result.steps { Text(steps.map(\.role).joined(separator:" · ")) }
                    if let missed=reply.result.incomplete_tasks,!missed.isEmpty {
                        Text("Incomplete tasks " + missed.joined(separator:", "))
                    }
                    ForEach(Array(reply.documents.enumerated()),id:\.offset){_,ref in
                        Text("\(ref.document_id.uuidString) · \(ref.ordinal) · \(ref.revision)").font(.caption)
                    }
                    Button("Append response to draft") { draft += (draft.isEmpty ? "" : "\n\n") + reply.result.text }
                }
            }
            Section("Private artifact") {
                TextField("Project",text:$project)
                TextField("Title",text:$title)
                TextField("Draft",text:$draft,axis:.vertical).lineLimit(4...18)
                Text("\(draft.utf8.count) of 12,000 bytes")
                if !draft.isEmpty { ShareLink(item:draft) { Text("Export text") } }
                Button("Save new copy") { Task { await library("save") } }.disabled(!canSave)
                if let origin {
                    Button("Save revision of \(origin.title) v\(origin.revision)") {
                        Task { await library("save",origin) }
                    }.disabled(!canSave || origin.revision>=100)
                }
            }
            if let saved=origin {
                StudioDownloadView(api:api, workspace:workspace, saved:saved).id(saved.key)
                Section("Request external review") {
                    Button("Load approved destination") {Task {await prepareDelivery(saved)}}
                    if let host=deliveryHost {
                        Text("Review saved version \(saved.revision) for "+host+deliveryPath(deliveryEffect.isEmpty ? nil : deliveryEffect))
                        Picker("External action",selection:$deliveryEffect){
                            Text("Deliver artifact").tag("")
                            ForEach(deliveryActions,id:\.self){Text($0).tag($0)}
                        }
                        Text(verbatim:saved.content.text).font(.caption).textSelection(.enabled)
                        TextField("Objective UUID (required for additional actions)",text:$objectiveID).textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !objectiveID.isEmpty {
                            TextField("Task ID",text:$agentID).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Text("The text must match that retained objective task exactly.").font(.caption)
                        }
                        Button("Request administrator review") {confirmDelivery=true}
                            .disabled((!deliveryEffect.isEmpty && objectiveID.isEmpty) || (!objectiveID.isEmpty && (UUID(uuidString:objectiveID)==nil || agentID.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression)==nil)))
                            .confirmationDialog("Share this saved version with administrators for review?",isPresented:$confirmDelivery,titleVisibility:.visible) {
                                Button("Request review") {Task {await requestDelivery(saved,host)}}
                                Button("Cancel",role:.cancel){}
                            } message: {Text("Destination: https://"+host+deliveryPath(deliveryEffect.isEmpty ? nil : deliveryEffect)+". Sending externally requires separate author consent.")}
                    }
                }
            }
            Section("Library") {
                Button("Browse latest") { Task { await library("browse") } }
                ForEach(versions,id:\.key){ row in
                    DisclosureGroup("\(row.project) / \(row.title) · v\(row.revision)") {
                        Text(verbatim:row.content.text).textSelection(.enabled)
                        Button("Open in editor") { opening=row }
                        if let review = row.restore, history == row.id, row.revision < review.revision, review.revision < 100 {
                            Button("Restore v\(row.revision) as v\(review.revision + 1)") { restoring = row }
                        }
                        Button("Version history") { Task { await library("history",row) } }
                    }.buttonStyle(.borderless)
                }
                if offset>0 { Button("Previous page") { page(-30) } }
                if versions.count==30 { Button("Next page") { page(30) } }
            }
        }.disabled(busy).navigationTitle("Studios")
        .fileImporter(isPresented: $choosingTable,
                      allowedContentTypes: workbook ? [UTType(filenameExtension: "xlsx") ?? .spreadsheet] : [.commaSeparatedText]) { result in
            guard case .success(let url) = result, studio=="data", csv.isEmpty, !busy else { return }
            busy=true
            Task { @MainActor [workbook, workspace] in
                defer { busy=false }
                do {
                    let value=try await api.tableDraft(workspace: workspace, file: url, workbook: workbook)
                    guard self.workspace==workspace, studio=="data", csv.isEmpty else { return }
                    csv=value
                    notice="Review the CSV before running locally. No model has run."
                } catch { notice="Check the table format, size and private parser availability." }
            }
        }
        .confirmationDialog("Save this earlier version as a new private revision?",
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            titleVisibility: .visible, presenting: restoring) { row in
            Button("Restore v\(row.revision)") { Task { await library("restore_document", row) } }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Restore the project, title and content of \(row.title). Your editor draft is unchanged.")
        }
        .alert("Replace the editor draft?",isPresented:Binding(get:{opening != nil},set:{if !$0 {opening=nil}}),presenting:opening){ row in
            Button("Open",role:.destructive) {
                draft=row.content.text;project=row.project;title=row.title;origin=row
                studio=row.content.studio;reply=nil;notice=""
            }
            Button("Cancel",role:.cancel){}
        }
    }

    private func page(_ delta:Int){
        Task { await library(history==nil ? "browse":"history",nil,offset+delta) }
    }

    @MainActor private func summarize() async {
        guard !busy, studio=="data" else { return }
        let source=csv
        busy=true;reply=nil;analysis=nil;notice=""
        defer {busy=false}
        do {
            let profile=try await api.profileCsv(workspace:workspace,csv:source)
            if !Task.isCancelled, source==csv, studio=="data" {analysis=profile}
        } catch {notice="Statistics unavailable. Check CSV format and workspace access."}
    }

    @MainActor private func run() async {
        analysis=nil
        guard !busy else { return }
        busy=true;reply=nil;notice=""
        defer {busy=false}
        let selected=doi;doi=""
        do { reply=try await api.studio(workspace:workspace,task:studio,prompt:prompt,documents:documents,csv:csv,doi:selected,useDataCite:useDataCite) }
        catch { notice="Local studio unavailable. Check model, permissions and input size." }
    }

    @MainActor private func prepareDelivery(_ saved:StudioAsset) async {
        guard !busy else{return};busy=true;deliveryHost=nil;defer{busy=false}
        do {
            let actor=try await api.approvalIdentity()
            guard actor==saved.actor_id else{throw APIError.invalidResponse}
            let data=try await api.artifactRequest(workspace:workspace,actor:actor,values:["operation":"delivery","action":"list"])
            let inbox=try JSONDecoder().decode(DeliveryInbox.self,from:data)
            try inbox.validate(workspace:workspace,actor:actor,action:"list",target:nil)
            guard let host=inbox.destination,host.range(of:"^[a-z0-9.-]{1,253}$",options:.regularExpression) != nil else{throw APIError.invalidResponse}
            deliveryActions=inbox.enabled_actions ?? [];deliveryEffect="";deliveryHost=host
        } catch {notice="No approved delivery destination available."}
    }
    @MainActor private func requestDelivery(_ saved:StudioAsset,_ host:String) async {
        guard !busy else{return};busy=true;defer{busy=false}
        do {
            let actor=try await api.approvalIdentity();let id=UUID()
            guard actor==saved.actor_id else{throw APIError.invalidResponse}
            var fields:[String:Any]=["operation":"delivery","action":"request","id":id.uuidString.lowercased(),"artifact":saved.id.uuidString.lowercased(),"revision":saved.revision,"content":["studio":saved.content.studio,"text":saved.content.text],"host":host,"consent":true]
            if !deliveryEffect.isEmpty {
                guard deliveryActions.contains(deliveryEffect), !objectiveID.isEmpty else {throw APIError.invalidResponse}
                fields["external_action"]=deliveryEffect
            }
            let objective=UUID(uuidString:objectiveID)
            if !objectiveID.isEmpty {
                guard let objective,agentID.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression) != nil else{throw APIError.invalidResponse}
                fields["objective_id"]=objective.uuidString.lowercased();fields["agent_id"]=agentID
            }
            let data=try await api.artifactRequest(workspace:workspace,actor:actor,values:fields)
            let inbox=try JSONDecoder().decode(DeliveryInbox.self,from:data)
            try inbox.validate(workspace:workspace,actor:actor,action:"request",target:nil)
            guard inbox.entries.count==1,let entry=inbox.entries.first,entry.id==id,entry.author==actor,entry.artifact==saved.id,entry.revision==saved.revision,entry.host==host,entry.objective_id==objective,entry.agent_id==(objective==nil ? nil:agentID),entry.external_action==(deliveryEffect.isEmpty ? nil:deliveryEffect),entry.state=="pending" else{throw APIError.invalidResponse}
            deliveryHost=nil;notice="Review requested. Open approvals to inspect the request."
        } catch {deliveryHost=nil;notice="Review request unconfirmed. Refresh approvals before trying again."}
    }

    @MainActor private func library(_ action:String,_ row:StudioAsset?=nil,_ start:Int=0) async {
        guard !busy else { return }
        busy=true;notice=""
        defer {busy=false}
        do {
            let actor=try await api.approvalIdentity()
            var fields:[String:Any]=["operation":action]
            let target=row?.id ?? (action=="history" ? history : nil)
            let id=target ?? UUID()
            if action=="restore_document" {
                guard let row, let review = row.restore, row.actor_id == actor, row.workspace_id == workspace,
                      history == row.id, !row.published else { throw APIError.invalidResponse }
                fields["id"]=id.uuidString.lowercased()
                fields["actor_id"]=actor.uuidString.lowercased()
                fields["revision"]=review.revision
                fields["source_revision"]=row.revision
                fields["digest"]=review.digest
                fields["confirmed"]=true
            } else if action=="save" {
                fields["id"]=id.uuidString.lowercased()
                fields["revision"]=row?.revision ?? 0
                fields["project"]=project
                fields["title"]=title
                fields["content"]=["studio":studio,"text":draft]
            } else {
                fields["offset"]=start
                if action=="history" { fields["id"]=id.uuidString.lowercased() }
            }
            let data=try await api.artifactRequest(workspace:workspace,actor:actor,values:fields)
            let rows=try JSONDecoder().decode([StudioAsset].self,from:data)
            guard rows.count<=30,rows.allSatisfy({
                $0.workspace_id==workspace && $0.actor_id==actor && $0.kind=="artifact" &&
                choices.contains($0.content.studio) && (action=="browse" || $0.id==id)
            }) else { throw APIError.invalidResponse }
            if action=="restore_document" {
                guard let row, let review = row.restore, rows.count == 1, let saved = rows.first,
                      saved.revision == review.revision + 1, !saved.published, saved.title == row.title,
                      saved.project == row.project, saved.content.studio == row.content.studio,
                      saved.content.text == row.content.text else { throw APIError.invalidResponse }
                if origin?.id == row.id { origin = nil }
                versions=[];history=nil;offset=0
                notice="Restored as v\(saved.revision). Your editor draft is unchanged."
            } else if action=="save" {
                guard rows.count==1,let saved=rows.first,saved.revision==(row?.revision ?? 0)+1,
                      saved.content.text==draft,saved.content.studio==studio else { throw APIError.invalidResponse }
                origin=saved;versions=[];history=nil;offset=0;notice="Saved v\(saved.revision)"
            } else {
                history=target;versions=rows;offset=start
                if rows.isEmpty {notice="No more artifacts."}
            }
        } catch { versions=[];offset=0;history=nil;notice="Action unconfirmed. Refresh the library before saving again." }
    }
}

struct GroupedCSV: Decodable {
    struct Group: Decodable {
        let label: String
        let numeric, missing, other: Int
        let mean, minimum, maximum, total, median: String?
    }
    let rows: Int
    let group_by, measure: String
    let groups: [Group]
    var valid: Bool {
        guard (1...250).contains(rows), (1...rows).contains(groups.count),
              Set(groups.map { Data($0.label.utf8) }).count == groups.count else {return false}
        var count=0
        for g in groups {
            guard g.label.utf8.count<=256, [g.numeric,g.missing,g.other].allSatisfy({(0...rows).contains($0)}),
                  g.numeric+g.missing+g.other>0 else {return false}
            count+=g.numeric+g.missing+g.other
            for value in [g.mean,g.minimum,g.maximum,g.total,g.median] {
                if g.numeric==0 { if value != nil {return false} }
                else if value?.range(of:#"^-?[0-9]{1,15}(?:[.][0-9]{1,9})?\z"#,options:.regularExpression)==nil {return false}
            }
        }
        return count==rows
    }
}

private struct CSVGroupsView: View {
    let api: NativeAPI
    let workspace: UUID
    let csv: String
    let profile: StudioReply.Profile
    @State private var grouping=0
    @State private var measure=0
    @State private var result=[GroupedCSV.Group]()
    @State private var pending=false
    @State private var error=""
    var body: some View {
        Section("Compare groups") {
            Picker("Group by",selection:$grouping) {
                ForEach(profile.columns.indices,id:\.self){i in Text(profile.columns[i].name).tag(i)}
            }
            Picker("Measure",selection:$measure) {
                ForEach(profile.columns.indices,id:\.self){i in Text(profile.columns[i].name).tag(i)}
            }
            Button(pending ? "Computing…" : "Send CSV for private grouping without a model") {
                result=[];error="";pending=true
            }
            if !error.isEmpty {Text(error)}
            ForEach(result.indices,id:\.self){i in
                let g=result[i]
                VStack(alignment:.leading) {
                    Text(g.label.isEmpty ? "(Missing)" : g.label).bold()
                    Text("\(g.numeric) numeric · \(g.missing) missing · \(g.other) other")
                    if let sum=g.total, let mean=g.mean, let median=g.median, let low=g.minimum, let high=g.maximum {
                        Text("Sum \(sum) · Mean \(mean) · Median \(median) · Min \(low) · Max \(high)").font(.caption)
                    }
                }
            }
        }
        .disabled(pending)
        .onAppear {measure=profile.columns.count-1}
        .onChange(of:grouping){_,_ in result=[];error=""}
        .onChange(of:measure){_,_ in result=[];error=""}
        .task(id:pending) {
            guard pending else {return}
            defer { pending=false }
            guard profile.columns.indices.contains(grouping), profile.columns.indices.contains(measure) else {return}
            do {
                let groups=try await api.groupCsv(workspace:workspace,csv:csv,by:profile.columns[grouping].name,
                    measure:profile.columns[measure].name,rows:profile.rows)
                if !Task.isCancelled {result=groups}
            } catch {if !Task.isCancelled {error="Group statistics unavailable. Check workspace access."}}
        }
    }
}

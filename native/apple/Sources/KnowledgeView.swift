import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeReply<T:Decodable>: Decodable {
    let operation:String
    let data:T
}

private struct KnowledgeDocument: Decodable, Identifiable {
    let id: UUID
    let revision, title, visibility, expires_at: String
}
private struct Filing: Decodable {
    let document_id: UUID
    let collection: String
}
private struct Note: Decodable, Identifiable {
    let id: UUID
    let content, visibility, expires_at: String
}
private struct Ingestion: Decodable, Identifiable {
    let id, document_id: UUID
    let state: String
}
private struct Passage: Decodable {
    let document_id: UUID
    let revision, content: String
    let ordinal, start_character: Int
    var key: String { document_id.uuidString + revision + String(ordinal) }
}

struct KnowledgeView: View {
    let api: NativeAPI
    let workspace: UUID
    @State private var includeImages=false
    @State private var choosingDocument=false
    @State private var documents: [KnowledgeDocument] = []
    @State private var filings: [Filing] = []
    @State private var notes: [Note] = []
    @State private var jobs: [Ingestion] = []
    @State private var results: [Passage] = []
    @State private var search = ""
    @State private var searchMethod = "text"
    @State private var collection = ""
    @State private var title = ""
    @State private var content = ""
    @State private var pendingIngest: UUID?
    @State private var rebuild: (document: UUID, request: UUID)?
    @State private var media = "text/plain"
    @State private var note = ""
    @State private var days = 30
    @State private var busy = false
    @State private var message = ""
    private var folder: String { collection.trimmingCharacters(in:.whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section("Library") {
                NavigationLink("Source retention, exact citations and deletion history") {KnowledgeLifecycleView(api:api,workspace:workspace)}
                Button("Refresh documents and memory") { perform("list") }
                NavigationLink("Review duplicates and local indexes") { KnowledgeIndexReview(api: api, workspace: workspace) }
                if busy { ProgressView() }
                if !message.isEmpty { Text(message) }
                TextField("Collection name or blank for all",text:$collection)
                    .onChange(of:collection){ _,_ in results = [] }
                TextField("Query",text:$search).onChange(of:search){ _,_ in results = [] }
                Picker("Search method",selection:$searchMethod) {
                    Text("Full text").tag("text")
                    Text("Local vector").tag("vector")
                    Text("Full text and local vector").tag("hybrid")
                }.onChange(of:searchMethod){ _,_ in results = [] }
                Button("Search authorized passages") { perform("search") }
                    .disabled(folder.count > 80 || search.count > 256 || search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                ForEach(results,id:\.key) { hit in
                    Text(verbatim:hit.content).textSelection(.enabled)
                    Text("\(hit.document_id.uuidString) · excerpt \(hit.ordinal) · character \(hit.start_character) · \(hit.revision)")
                        .font(.caption).textSelection(.enabled)
                    NavigationLink("Read current exact citation") {KnowledgeLifecycleView(api:api,workspace:workspace,initialKind:"document",initialID:hit.document_id,initialOrdinal:hit.ordinal)}
                }
            }
            Section("Private document") {
                Toggle("Recognize up to three embedded office PNGs, including potentially hidden text",isOn:$includeImages).disabled(pendingIngest != nil)
                Text("Up to 32 KiB. UTF-8 text, Markdown, CSV and JSON stay on this device until ingestion. Office files, PDFs and PNGs go to the workspace for extraction. Review the draft before saving.")
                Button("Choose file for text extraction"){choosingDocument=true}
                    .disabled(!content.isEmpty || busy || pendingIngest != nil)
                    .fileImporter(isPresented:$choosingDocument,allowedContentTypes:
                        (previewExtensions + Array(knowledgeTextTypes.keys)).compactMap{UTType(filenameExtension:$0)}) { result in
                        guard !busy,pendingIngest == nil,content.isEmpty,let url=try? result.get() else{return}
                        let recognize=includeImages
                        includeImages=false
                        busy=true;message=""
                        Task { @MainActor in
                            defer {busy=false}
                            do {
                                let draft=try await api.knowledgeDraft(workspace:workspace,file:url,includeImages:recognize)
                                guard !Task.isCancelled,content.isEmpty else {return}
                                content=draft.text
                                media=draft.media
                                if title.isEmpty {title=String(url.lastPathComponent.prefix(160))}
                                message="Review and edit the extraction before queuing ingestion."
                            }catch{message="Unable to extract this file. Check the format, size and parser settings."}
                        }
                    }
                TextField("Document title",text:$title).disabled(pendingIngest != nil)
                Picker("Document format",selection:$media) {
                    Text("Plain text").tag("text/plain")
                    Text("Markdown").tag("text/markdown")
                    Text("CSV").tag("text/csv")
                    Text("JSON").tag("application/json")
                }.disabled(pendingIngest != nil)
                TextField("Document content",text:$content,axis:.vertical).lineLimit(3...12).disabled(pendingIngest != nil)
                Text("\(content.utf8.count) of 32,768 bytes")
                Button(pendingIngest == nil ? "Queue private ingestion" : "Retry same document") {
                    perform("ingest",pendingIngest ?? UUID())
                }
                .disabled(!(1...160).contains(title.count) || !(1...32768).contains(content.utf8.count))
                if let pendingIngest {
                    Text("Unconfirmed request "+pendingIngest.uuidString+". Check ingestion jobs before starting a new request.")
                    Button("Abandon retry and edit") { self.pendingIngest = nil }
                }
            }
            Section("Ingestion jobs") {
                if let rebuild {
                    Text("Unconfirmed rebuild " + rebuild.request.uuidString + " for " + rebuild.document.uuidString)
                    Button("Retry same rebuild") { perform("reindex", rebuild.document) }
                    Button("Abandon retry without cancelling the job") { self.rebuild = nil }
                }
                ForEach(jobs) { row in
                    Text(row.state + " · " + row.document_id.uuidString + " · request " + row.id.uuidString).font(.caption)
                }
            }
            Section("Documents") {
                ForEach(documents) { row in
                    DisclosureGroup(row.title) {
                        Text(row.visibility + " · expires " + row.expires_at)
                        Text(row.id.uuidString).textSelection(.enabled)
                        Text(filings.first(where:{$0.document_id==row.id})?.collection ?? "Unfiled")
                        Button(folder.isEmpty ? "Remove from collection" : "File in " + folder) { perform("file",row.id) }
                            .disabled(folder.count>80)
                        if row.visibility=="private" || jobs.contains(where: { $0.document_id == row.id }) {
                            Button("Rebuild local search index") { perform("reindex",row.id) }
                                .disabled(rebuild != nil || jobs.contains { $0.document_id == row.id &&
                                    ["queued","running","reconciliation_required"].contains($0.state) })
                        }
                        NavigationLink("Review source retention or deletion") {KnowledgeLifecycleView(api:api,workspace:workspace,initialKind:"document",initialID:row.id)}
                    }.buttonStyle(.borderless)
                }
            }
            Section("Memory") {
                TextField("Private preference",text:$note,axis:.vertical)
                Stepper("Keep \(days) days",value:$days,in:1...90)
                Button("Save private memory") { perform("remember") }.disabled(!(1...1024).contains(note.utf8.count))
                ForEach(notes) { row in
                    VStack(alignment:.leading) {
                        Text(verbatim:row.content)
                        Text(row.visibility + " · expires " + row.expires_at).font(.caption)
                        NavigationLink("Review memory retention or deletion") {KnowledgeLifecycleView(api:api,workspace:workspace,initialKind:"memory",initialID:row.id)}
                    }.buttonStyle(.borderless)
                }
            }
        }.navigationTitle("Knowledge").disabled(busy).task { await run("list",nil) }
    }

    private func perform(_ op:String,_ id:UUID?=nil) { Task { await run(op,id) } }

    @MainActor private func run(_ op:String,_ id:UUID?) async {
        guard !busy else { return }
        busy = true; message = ""; results = []
        defer { busy = false }
        do {
            switch op {
            case "search":
                var fields:[String:Any] = ["query":search,"method":searchMethod]
                if !folder.isEmpty { fields["collection"] = folder }
                let hits = try await api.knowledge([Passage].self,workspace:workspace,operation:op,fields:fields)
                guard hits.count<=20, Set(hits.map(\.key)).count==hits.count, hits.allSatisfy({
                    (0...511).contains($0.ordinal) && $0.revision.count==64 && $0.content.count<=1024
                }) else { throw APIError.invalidResponse }
                results = hits; message = "\(hits.count) passages"; return
            case "ingest","reindex":
                guard let id else { throw APIError.configuration }
                let job: UUID
                if op=="ingest" {
                    job = pendingIngest ?? id
                    pendingIngest = job
                } else {
                    if let rebuild, rebuild.document != id { throw APIError.configuration }
                    job = rebuild?.request ?? UUID()
                    rebuild = (document: id, request: job)
                }
                var fields:[String:Any] = ["id":job.uuidString.lowercased()]
                if op=="ingest" {
                    fields.merge(["visibility":"private","title":title,"content":content,"media_type":media]) { old,_ in old }
                } else { fields["document_id"] = id.uuidString.lowercased() }
                let row = try await api.knowledge(Ingestion.self,workspace:workspace,operation:op,fields:fields)
                guard row.id==job, op=="ingest" || row.document_id==id else { throw APIError.invalidResponse }
                guard ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(row.state)
                    else { throw APIError.invalidResponse }
                if op=="reindex" { rebuild = nil }
                if op=="ingest" { pendingIngest=nil; content = ""; title = ""; media = "text/plain"; includeImages=false }
            case "remember":
                _ = try await api.knowledge(UUID.self,workspace:workspace,operation:op,
                    fields:["content":note,"visibility":"private","retention_days":days])
                note = ""
            case "file":
                guard let id else { throw APIError.configuration }
                var fields:[String:Any] = [:]
                fields["document_id"] = id.uuidString.lowercased()
                if folder.isEmpty { fields["collection"] = NSNull() } else { fields["collection"] = folder }
                guard try await api.knowledge(Bool.self,workspace:workspace,operation:op,fields:fields)
                    else { throw APIError.invalidResponse }
            default: break
            }
            let docs = try await api.knowledge([KnowledgeDocument].self,workspace:workspace,operation:"documents")
            let groups = try await api.knowledge([Filing].self,workspace:workspace,operation:"filing")
            let memory = try await api.knowledge([Note].self,workspace:workspace,operation:"memories")
            let queue = try await api.knowledge([Ingestion].self,workspace:workspace,operation:"ingests")
            guard [docs.count,groups.count,memory.count,queue.count].allSatisfy({$0<=100}) else { throw APIError.invalidResponse }
            if let rebuild, queue.contains(where: { $0.id == rebuild.request && $0.document_id == rebuild.document &&
                ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains($0.state) }) {
                self.rebuild = nil
            }
            documents = docs; filings = groups; notes = memory; jobs = queue
            message = "\(docs.count) documents · \(memory.count) memories"
        } catch {
            documents = []; filings = []; notes = []; jobs = []
            message = "Unavailable or change unconfirmed. Refresh before resubmitting."
        }
    }
}

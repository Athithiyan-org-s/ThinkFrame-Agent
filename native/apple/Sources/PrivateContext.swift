import SwiftUI

struct PrivatePreview: Decodable {
    let id, actor_id, workspace_id: UUID
    let model_id, prompt, mode, digest: String
    let max_output: Int
    let documents: [StudioReply.Document]
    let memory_ids: [UUID]
}

struct PrivateContext: View {
    let api: NativeAPI
    let workspace: UUID
    let submitted: (UUID,Bool) -> Void
    @State private var objective = true
    @State private var message = ""
    @State private var collection = ""
    @State private var method = "text"
    @State private var query = ""
    @State private var memories = false
    @State private var preview: PrivatePreview?
    @State private var busy = false
    @State private var notice = ""
    @State private var uncertain = false

    var body: some View {
        Section {
            DisclosureGroup("New chat with private context") {
                if let preview {
                    Text(preview.model_id + " · up to \(preview.max_output) output tokens")
                    Text("Retrieval: \(method) · \(preview.documents.count) document excerpts · \(preview.memory_ids.count) memories")
                    if !preview.documents.isEmpty || !preview.memory_ids.isEmpty {
                        DisclosureGroup("Attributed private sources") {
                            ForEach(Array(preview.documents.enumerated()),id:\.offset) { _,doc in
                                Text("Document \(doc.document_id.uuidString) · rev \(String(doc.revision.prefix(12)))… · chunk \(doc.ordinal)").font(.caption)
                            }
                            ForEach(preview.memory_ids,id:\.self) { memoryId in
                                Text("Memory \(memoryId.uuidString)").font(.caption)
                            }
                        }
                    }
                    Text(verbatim:preview.prompt).textSelection(.enabled)
                    Text("This exact prompt goes to Google Gemini. Copies remain in retained requests even if you delete a source. Each objective follow-up needs separate authorization.")
                    if uncertain {
                        Text(preview.id.uuidString).textSelection(.enabled)
                        Button("Look up this request") { Task { await perform(lookup:true) } }
                    }
                    Button(uncertain ? "Retry only this ID and prompt" : "Authorize sending this prompt") {
                        Task { await perform() }
                    }
                    Button(uncertain ? "Dismiss without retrying" : "Discard preview") {
                        self.preview=nil;uncertain=false;notice=""
                    }
                } else {
                    Toggle("Adaptive objective",isOn:$objective)
                    TextField("New message",text:$message,axis:.vertical).lineLimit(2...8)
                    Text("\(message.utf8.count) of \(objective ? 400 : 2000) bytes")
                    TextField("Private document search",text:$query)
                    if !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                        TextField("Optional collection name",text:$collection).autocorrectionDisabled()
                        Picker("Document retrieval",selection:$method) {
                            Text("Full text").tag("text")
                            Text("Local vector").tag("vector")
                            Text("Full text and local vector").tag("hybrid")
                        }
                        Text("A collection, vector or hybrid search requires a matching private excerpt.")
                    }
                    Toggle("Include private memories if they fit",isOn:$memories)
                    Button("Preview without sending to Gemini") { Task { await perform() } }
                        .disabled(message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                            message.utf8.count > (objective ? 400 : 2000) || query.count>256 || (!query.isEmpty && collection.count>80) ||
                            (!memories && query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
                }
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice) }
            }.buttonStyle(.borderless).disabled(busy)
        }
    }

    @MainActor private func perform(lookup:Bool=false) async {
        guard !busy else { return }
        busy=true;notice=""
        defer { busy=false }
        do {
            let id=preview?.id ?? UUID()
            var command:[String:Any]=["operation":preview==nil ? "context_preview":"context_submit",
                "mode":objective ? "objective":"chat","prompt":message,"id":id.uuidString.lowercased(),
                "use_memories":memories,"max_output":256]
            if !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                command["document_query"]=query
                command["method"]=method
                let folder=collection.trimmingCharacters(in:.whitespacesAndNewlines)
                if !folder.isEmpty { command["collection"]=folder }
            }
            if let preview {
                command["digest"]=preview.digest;command["consent"]=true
                if lookup { command=["operation":"read","id":id.uuidString.lowercased()] }
                try await api.confirmContext(workspace:workspace,values:command,preview:preview)
                self.preview=nil;uncertain=false;message="";query="";collection="";method="text";memories=false
                submitted(id,objective)
            } else {
                preview=try await api.privatePreview(workspace:workspace,id:id,values:command)
            }
        } catch {
            uncertain=preview != nil
            notice=uncertain ? "Submission unconfirmed. Look up this ID before creating a new request." : "Private context unavailable. Check access, matching sources and size."
        }
    }
}

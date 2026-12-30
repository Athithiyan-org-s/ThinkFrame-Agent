import SwiftUI

struct EvidencePreview: Decodable {
    let id, actor_id, workspace_id: UUID
    let prompt, digest: String
}

struct LocalSynthesis: View {
    let api: NativeAPI
    let workspace: UUID
    let rows: [GeminiRun]
    var retained: RetainedGeminiObjective? = nil
    var retainedIDs: [UUID] = []
    @State private var goal = "Compare these answers and explain differences. Cite the source IDs."
    @State private var preview: EvidencePreview?
    @State private var notice = ""
    @State private var busy = false
    @State private var saved = false

    var body: some View {
        DisclosureGroup("Synthesize on the local model") {
            Text("Use the workspace server’s local model. Approved excerpts will remain in local history even if the original is removed.")
            if rows.count>1 {
                Button("Use advisory review criteria") {
                    goal="Advisory review only. For each excerpt, cite its ID and assess accuracy, completeness, clarity, relevance and instruction following. Explain evidence and limitations. Mark unknowns, especially when the original question or necessary facts are missing. Do not infer a winner from incomplete evidence."
                    preview=nil;notice="";saved=false
                }
            }
            TextField("Local objective",text:$goal,axis:.vertical)
                .onChange(of:goal){ _,_ in preview=nil;notice="";saved=false }
            if let preview {
                Text(verbatim:preview.prompt).textSelection(.enabled)
                Button("Authorize this copy and queue local analysis") { Task { await submit() } }.disabled(saved)
            } else {
                Button("Preview exact excerpts") { Task { await submit() } }
                    .disabled(goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || goal.utf8.count>400)
            }
            if !notice.isEmpty { Text(notice).font(.footnote) }
        }.disabled(busy)
    }

    @MainActor private func submit() async {
        guard !busy, !saved, let actor=retained?.actor_id ?? rows.first?.actor_id else { return }
        busy=true;notice=""
        defer {busy=false}
        do {
            let id=preview?.id ?? UUID()
            let data:Data
            if let retained {
                data=try await api.transferRetainedEvidence(workspace:workspace,group:retained,ids:retainedIDs,goal:goal,id:id,preview:preview)
            } else {
                data=try await api.transferEvidence(workspace:workspace,rows:rows,goal:goal,id:id,preview:preview)
            }
            if let preview {
                let job=try JSONDecoder().decode(LocalRun.self,from:data)
                try job.validate(workspace:workspace)
                guard job.id==id, job.mode=="team", job.actor_id==actor,
                      job.prompt.utf8.elementsEqual(preview.prompt.utf8) else { throw APIError.invalidResponse }
                saved=true;notice="Saved in local team runs · " + id.uuidString
            } else {
                let copy=try JSONDecoder().decode(EvidencePreview.self,from:data)
                struct Payload: Decodable {
                    struct Source:Decodable { let id:UUID; let model,excerpt:String; let receipt_id:UUID? }
                    let objective:String
                    let recovery_root:UUID?
                    let sources:[Source]
                }
                let info=try JSONDecoder().decode(Payload.self,from:Data(copy.prompt.utf8))
                guard copy.id==id,copy.actor_id==actor,copy.workspace_id==workspace,
                      copy.digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                      info.objective.utf8.elementsEqual(goal.utf8),info.recovery_root==retained?.root_id
                else {throw APIError.invalidResponse}
                if let retained {
                    guard info.sources.map(\.id)==retainedIDs, info.sources.allSatisfy({item in
                        !item.excerpt.isEmpty && retained.entries.contains(where:{
                            $0.id==item.id && $0.receipt_id != nil && $0.receipt_id==item.receipt_id && $0.answer_state=="available"
                        })
                    }) else {throw APIError.invalidResponse}
                } else {
                    guard info.sources.count==rows.count,zip(info.sources,rows).allSatisfy({item,row in
                        item.id==row.id && item.model==row.model_id && !item.excerpt.isEmpty &&
                        (row.answer ?? "").utf8.starts(with:item.excerpt.utf8)
                    }) else {throw APIError.invalidResponse}
                }
                preview=copy
            }
        } catch {notice="Unavailable or unconfirmed. Check local history before retrying the same request."}
    }
}

struct RetainedSynthesis: View {
    let api:NativeAPI
    let group:RetainedGeminiObjective
    @State private var selected:[UUID]=[]
    var body:some View {
        DisclosureGroup("Start a new local objective") {
            Text("Choose up to three verified retained answers. No expired prompt is restored or hosted request replayed.")
            ForEach(group.entries.filter{$0.answer_state=="available" && $0.receipt_id != nil}) {row in
                Toggle(row.node+" · "+row.id.uuidString,isOn:Binding(
                    get:{selected.contains(row.id)},
                    set:{on in
                        if on && !selected.contains(row.id) && selected.count<3 {selected.append(row.id)}
                        if !on {selected.removeAll{$0==row.id}}
                    })).disabled(selected.count>=3 && !selected.contains(row.id))
            }
            if !selected.isEmpty {
                LocalSynthesis(api:api,workspace:group.workspace_id,rows:[],retained:group,retainedIDs:selected)
                    .id(selected)
            }
        }
    }
}

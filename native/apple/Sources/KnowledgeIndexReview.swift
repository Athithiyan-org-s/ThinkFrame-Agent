import SwiftUI

private struct IndexedSource: Decodable, Identifiable {
    let id: UUID
    let title, revision: String
    let publication_id: UUID?
}

private struct IndexPair: Decodable {
    let kind, method: String
    let left_id, right_id: UUID
    let similarity: Double
}

private struct IndexReport: Decodable {
    let workspace_id, actor_id: UUID
    let documents: [IndexedSource]
    let matches: [IndexPair]
    let truncated: Bool

    func validate(workspace: UUID, actor: UUID) throws {
        let ids = Set(documents.map(\.id))
        guard workspace == workspace_id, actor == actor_id, documents.count <= 100,
              ids.count == documents.count, matches.count <= 50 else { throw APIError.invalidResponse }
        for doc in documents {
            guard (1...160).contains(doc.title.unicodeScalars.count),
                  doc.revision.utf8.count == 64,
                  doc.revision.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw APIError.invalidResponse }
        }
        for pair in matches {
            guard pair.left_id.uuidString < pair.right_id.uuidString,
                  (0.85...1.0).contains(pair.similarity),
                  pair.method == "cosine" || (pair.method == "exact" && pair.similarity == 1),
                  (pair.kind == "memory" && pair.method == "exact") ||
                    (pair.kind == "document" && ids.contains(pair.left_id) && ids.contains(pair.right_id))
            else { throw APIError.invalidResponse }
        }
    }
}

private struct IndexAcknowledgement: Decodable {
    let workspace_id, actor_id, document_id, publication_id: UUID
    let revision: String
    let reused: Bool
}

struct KnowledgeIndexReview: View {
    let api: NativeAPI
    let workspace: UUID
    @Environment(\.scenePhase) private var scene
    @State private var report: IndexReport?
    @State private var selected: IndexedSource?
    @State private var request: Task<Void, Never>?
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                Button("Review duplicates and local indexes") { load() }
                if request != nil { ProgressView() }
                if !message.isEmpty { Text(message) }
            }
            if let report {
                Section("Exact copies and similar documents") {
                    Text("Matches at 85% or higher. Reviewing leaves all sources unchanged.")
                    if report.truncated { Text("Only a subset of sources or matches is shown.") }
                    if report.matches.isEmpty { Text("No matches found in this review.") }
                    ForEach(report.matches.indices, id: \.self) { index in
                        let pair = report.matches[index]
                        Text(pair.method == "exact" ? "Exact copy" : String(format: "%.1f%% similarity", pair.similarity * 100))
                        ForEach([pair.left_id, pair.right_id], id: \.self) { id in
                            let label = report.documents.first(where: { $0.id == id })?.title ?? pair.kind
                            NavigationLink {
                                KnowledgeLifecycleView(api: api, workspace: workspace, initialKind: pair.kind, initialID: id)
                            } label: {
                                Text(verbatim: label + " · " + id.uuidString)
                            }
                        }
                    }
                }
                Section("Local search indexes") {
                    Text("Clearing an index keeps the document and keyword search. Rebuild to restore semantic search.")
                    ForEach(report.documents) { doc in
                        if doc.publication_id != nil {
                            Button { selected = doc } label: {
                                Text(verbatim: "Clear index… " + doc.title + " · " + doc.id.uuidString)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Index review")
        .disabled(request != nil || scene != .active)
        .alert(item: $selected) { doc in
            Alert(title: Text("Clear this local index?"),
                  message: Text(verbatim: doc.title + " · " + doc.id.uuidString),
                  primaryButton: .destructive(Text("Clear index")) { load(doc) },
                  secondaryButton: .cancel())
        }
        .onDisappear { dismissReview() }
        .onChange(of: scene) { _, value in if value != .active { dismissReview() } }
    }

    private func dismissReview() {
        request?.cancel()
        request = nil
        report = nil
        selected = nil
        message = ""
    }

    @MainActor private func load(_ source: IndexedSource? = nil) {
        guard request == nil, scene == .active else { return }
        let reviewedActor = report?.actor_id
        report = nil
        message = ""
        request = Task {
            defer { if !Task.isCancelled { request = nil } }
            do {
                let actor = try await api.approvalIdentity()
                try Task.checkCancellation()
                if let source {
                    guard actor == reviewedActor, let publication = source.publication_id else { throw APIError.invalidResponse }
                    let receipt = try await api.knowledge(IndexAcknowledgement.self, workspace: workspace,
                        operation: "invalidate_index", fields: [
                            "document_id": source.id.uuidString.lowercased(), "revision": source.revision,
                            "publication_id": publication.uuidString.lowercased(), "confirm": true
                        ])
                    try Task.checkCancellation()
                    guard receipt.actor_id == actor, receipt.workspace_id == workspace,
                          receipt.document_id == source.id, receipt.revision == source.revision,
                          receipt.publication_id == publication else { throw APIError.invalidResponse }
                    message = "The reviewed index was cleared. A later rebuild is unaffected."
                } else {
                    let data = try await api.knowledge(IndexReport.self, workspace: workspace, operation: "consolidate")
                    try Task.checkCancellation()
                    try data.validate(workspace: workspace, actor: actor)
                    report = data
                }
            } catch {
                if !Task.isCancelled {
                    message = source == nil ? "Review unavailable. Check local semantic knowledge settings." :
                        "Index change unconfirmed. Review current indexes before another change."
                }
            }
        }
    }
}

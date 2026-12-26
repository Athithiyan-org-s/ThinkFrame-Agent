import SwiftUI
import CryptoKit

let externalActionPaths = [
    "create_work_item_v1":"/thinkframe/work-items",
    "publish_review_notice_v1":"/thinkframe/review-notices"
]
func deliveryPath(_ effect:String?) -> String {
    guard let effect else {return "/thinkframe/artifacts"}
    return externalActionPaths[effect] ?? ""
}

struct DeliveryInbox: Decodable {
    struct Entry: Decodable, Identifiable {
        let id, workspace_id, author, artifact: UUID
        let reviewer: UUID?
        let revision: Int
        let host, state, expires_at, digest: String
        let objective_id:UUID?
        let agent_id,binding_digest,receipt_outcome,receipt_observed_at:String?
        let receipt_id:UUID?
        let receipt_digest:String?
        let external_action:String?
        var active: Bool { ["pending","approved","queued"].contains(state) }
    }
    let workspace_id, actor_id: UUID
    let admin: Bool
    let destination:String?
    let enabled_actions:[String]?
    let entries: [Entry]
    let body: String?

    func validate(workspace: UUID, actor: UUID, action: String, target: Entry?) throws {
        guard workspace == workspace_id, actor == actor_id, entries.count <= 50,
              (enabled_actions ?? []).count <= 2, (enabled_actions ?? []).allSatisfy({externalActionPaths[$0] != nil}),
              Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ item in
                  item.workspace_id == workspace && (item.author == actor || admin) &&
                  item.host.count <= 253 && item.host.range(of:"^[a-z0-9.-]+$",options:.regularExpression) != nil &&
                  item.digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil &&
                  (item.external_action == nil || (externalActionPaths[item.external_action!] != nil && item.objective_id != nil)) &&
                  (item.objective_id == nil) == (item.agent_id == nil) &&
                  (item.objective_id == nil) == (item.binding_digest == nil) &&
                  (item.binding_digest?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil || item.binding_digest == nil)
              }) else { throw APIError.invalidResponse }
        if let target {
            guard entries.count == 1, let row = entries.first, row.id == target.id,
                  row.host == target.host, row.digest == target.digest, row.author == target.author,
                  row.artifact == target.artifact, row.revision == target.revision,
                  row.objective_id == target.objective_id, row.agent_id == target.agent_id, row.binding_digest == target.binding_digest, row.external_action == target.external_action else { throw APIError.invalidResponse }
        }
        if action == "review" {
            guard let body, body.utf8.count <= 128000,
                  SHA256.hash(data:Data(body.utf8)).map({ String(format:"%02x",$0) }).joined() == target?.digest
            else { throw APIError.invalidResponse }
        } else if body != nil { throw APIError.invalidResponse }
    }
}

struct DeliveryView: View {
    let api: NativeAPI
    let workspace, actor: UUID
    @State private var inbox: DeliveryInbox?
    @State private var busy = false
    @State private var notice = ""
    @State private var decision: String?

    var body: some View {
        Section("External artifact deliveries") {
            Button("Refresh delivery inbox") { Task { await load("list") } }
            if busy { ProgressView() }
            if !notice.isEmpty { Text(notice).font(.footnote) }
            if let inbox {
                ForEach(inbox.entries) { entry in
                    VStack(alignment:.leading, spacing:8) {
                        Text((entry.external_action ?? "Artifact delivery") + " · " + entry.state).bold()
                        Text("https://"+entry.host+deliveryPath(entry.external_action)).font(.caption)
                        Text("Version \(entry.revision) of \(entry.artifact.uuidString) by \(entry.author.uuidString)").font(.caption)
                        if let objective=entry.objective_id { Text("Objective "+objective.uuidString+" · task "+(entry.agent_id ?? "")).font(.caption) }
                        if let binding=entry.binding_digest {Text("Action binding "+binding).font(.caption)}
                        if let outcome=entry.receipt_outcome {Text("Authenticated receiver receipt: "+outcome+" · "+(entry.receipt_observed_at ?? "")+". No replay authorized.")}
                        else if entry.state == "unknown" { Text("Receipt uncertain. No automatic retry.") }
                        if entry.active {
                            Text("Expires " + entry.expires_at).font(.caption)
                            if let payload = inbox.body {
                                Text(verbatim:payload).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                                Text("SHA-256 " + entry.digest).font(.caption)
                                if inbox.admin && entry.author != actor && entry.state == "pending" {
                                    Button("Approve exact payload") { decision = "approve" }
                                    Button("Reject") { decision = "reject" }
                                }
                                if entry.author == actor && entry.state == "approved" && entry.reviewer != nil && entry.reviewer != actor {
                                    Button("Authorize external delivery") { decision = "queue" }
                                }
                                Button("Revoke",role:.destructive) { decision = "revoke" }
                            } else {
                                Button("Inspect payload") { Task { await load("review",entry) } }
                            }
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }.disabled(busy)
        .alert("Confirm delivery action",isPresented:Binding(get:{ decision != nil },set:{ if !$0 { decision = nil } }),presenting:decision) { action in
            Button(action == "queue" ? "Send externally" : action.capitalized,role:.destructive) {
                if let row = inbox?.entries.first { Task { await load(action,row) } }
            }
            Button("Cancel",role:.cancel) {}
        } message: { action in
            if let row = inbox?.entries.first {
                Text((action == "queue" ? "Sending may be irreversible. Send this JSON to " : "Apply to the exact payload for ") + "https://" + row.host + deliveryPath(row.external_action) + "?")
            }
        }
    }

    @MainActor private func load(_ action:String, _ entry:DeliveryInbox.Entry? = nil) async {
        guard !busy else { return }
        busy = true; inbox = nil; notice = ""
        defer { busy = false }
        do {
            var command:[String:Any] = ["operation":"delivery","action":action]
            if let entry {
                command["id"] = entry.id.uuidString.lowercased()
                if action != "review" {
                    command["digest"] = entry.digest; command["host"] = entry.host; command["consent"] = true
                    if let binding=entry.binding_digest { command["binding_digest"]=binding }
                    if let effect=entry.external_action {command["external_action"]=effect}
                }
            }
            let data = try await api.artifactRequest(workspace:workspace,actor:actor,values:command)
            let result = try JSONDecoder().decode(DeliveryInbox.self,from:data)
            try result.validate(workspace:workspace,actor:actor,action:action,target:entry)
            inbox = result
            if result.entries.isEmpty { notice = "No requests." }
        } catch { notice = "Inbox unavailable or action unconfirmed. Refresh before acting." }
    }
}

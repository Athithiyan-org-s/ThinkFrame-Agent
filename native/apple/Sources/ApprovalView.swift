import SwiftUI

struct ShareApproval: Decodable, Identifiable {
    let id: UUID
    let workspace_id: UUID
    let requester_id: UUID
    let document_id: UUID
    let title: String
    let action: String
    let revision: String
    let content_digest: String
    let state: String
    let reviewer_id: UUID?
    let expires_at: String
    func validate(workspace: UUID) throws {
        guard workspace_id == workspace, action == "share_document", title.count <= 160,
              revision.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              content_digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              ["pending","approved","rejected","revoked","executed","expired"].contains(state)
        else { throw APIError.invalidResponse }
    }
}

struct ApprovalView: View {
    let api: NativeAPI
    let membership: Membership
    @State private var actor: UUID?
    @State private var rows: [ShareApproval] = []
    @State private var document = ""
    @State private var pendingID = UUID()
    @State private var consent = false
    @State private var busy = false
    @State private var notice = ""
    @State private var decision: Decision?
    private struct Decision: Identifiable {
        let item: ShareApproval
        let operation: String
        var id: UUID { item.id }
    }
    var body: some View {
        Form {
            Section("Exact-content review") {
                Text("An independent administrator reviews document metadata and digest. Only the requester can publish after approval.")
                Button("Refresh approvals") { Task { await reload() } }.disabled(busy)
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote) }
                if actor != nil && membership.role != "viewer" {
                    TextField("Private document UUID", text: $document)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                        .onChange(of: document) { _, _ in pendingID = UUID(); consent = false }
                    Toggle("Consent to share after independent approval", isOn: $consent).disabled(busy)
                    Button("Request approval") { Task { await submit() } }
                        .disabled(busy || !consent || UUID(uuidString: document) == nil)
                }
            }
            if let actor, membership.role != "viewer" {
                DeliveryView(api:api,workspace:membership.id,actor:actor).id(actor)
            }
            ForEach(rows) { item in
                Section(item.title) {
                    Text(item.state.capitalized)
                    Text("Document: " + item.document_id.uuidString)
                    Text("Revision: " + item.revision).font(.caption).textSelection(.enabled)
                    Text("Content digest: " + item.content_digest).font(.caption).textSelection(.enabled)
                    Text("Expires: " + item.expires_at).font(.caption)
                    if membership.role != "viewer", let actor {
                        if item.requester_id != actor && ["owner","admin"].contains(membership.role) && item.state == "pending" {
                            decisionButton(item,"approve","Approve exact content")
                            decisionButton(item,"reject","Reject")
                        }
                        if item.requester_id == actor && ["pending","approved"].contains(item.state) {
                            decisionButton(item,"revoke","Revoke request")
                        }
                        if item.requester_id == actor && item.state == "approved" {
                            decisionButton(item,"execute","Publish to organization")
                        }
                    }
                }
            }
        }.navigationTitle("Approvals")
        .task { await reload() }
        .confirmationDialog("Confirm exact-content action", isPresented: Binding(get:{decision != nil},set:{if !$0 {decision=nil}}), titleVisibility: .visible) {
            if let action = decision {
                Button(action.operation == "execute" ? "Publish document" : action.operation.capitalized,
                       role: action.operation == "revoke" || action.operation == "execute" ? .destructive : nil) {
                    decision=nil; Task { await change(action) }
                }
            }
            Button("Cancel",role:.cancel){decision=nil}
        } message: {
            if let action=decision { Text(action.item.title + "\n" + action.item.content_digest + "\nThe server rechecks membership, expiry, revision and the digest.") }
        }
    }
    private func decisionButton(_ item: ShareApproval,_ operation: String,_ title: String) -> some View {
        Button(title) { decision=Decision(item:item,operation:operation) }.disabled(busy)
    }
    @MainActor private func reload() async {
        busy=true; defer{busy=false}
        do {
            let id=try await api.approvalIdentity()
            let result=try await api.approvals(workspace:membership.id)
            actor=id; rows=result; notice=""
        } catch { actor=nil; rows=[]; notice="Approvals unavailable or access denied." }
    }
    @MainActor private func submit() async {
        guard !busy,let actor,let id=UUID(uuidString:document),consent else{return}
        busy=true
        defer{busy=false}
        do {
            _=try await api.requestShare(workspace:membership.id,id:pendingID,document:id,actor:actor)
            document=""; consent=false; pendingID=UUID()
            await reload()
        } catch { notice="Request not confirmed. Refresh or retry the same document and request." }
    }
    @MainActor private func change(_ value: Decision) async {
        guard !busy,let actor else{return}
        busy=true
        defer{busy=false}
        do {
            _=try await api.changeShare(workspace:membership.id,item:value.item,action:value.operation,actor:actor)
            await reload()
        } catch { rows=[]; notice="Decision not confirmed. Refresh before another action." }
    }
}

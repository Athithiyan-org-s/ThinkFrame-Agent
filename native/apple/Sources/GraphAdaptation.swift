import SwiftUI

private struct AdaptiveProposal:Decodable,Identifiable {
    let id,workspace_id,actor_id,root_id:UUID
    let previous_revision,revision:Int
    let digest,previous_graph_digest,new_graph_digest,observation_digest,reason,status,created_at,expires_at:String
    let changed_nodes,added_nodes,removed_nodes:[String]
    let plan,proposing_agent,dependencies,capability_requirements,replacement_attempts,neural_replacements,alternatives,released_evidence:RouteJSONValue?
    let authorization_state:RouteJSONValue
    let partial_result:Bool?
    let continuation:RouteJSONValue?
}
private struct AdaptiveView:Decodable {
    struct Observation:Decodable {
        let digest,graph_digest:String
        let graph_revision:Int
        let activation_blockers:[String]
        let nodes,released_evidence:[RouteJSONValue]
        let capabilities,budget:RouteJSONValue
        let neural_replacement_blockers:RouteJSONValue?
    }
    let workspace_id,actor_id,id:UUID
    let operation,state,graph_digest:String
    let graph_revision:Int
    let plan:RouteJSONValue?
    let observation:Observation?
    let proposals:[AdaptiveProposal]?
    let proposal:AdaptiveProposal?
    let history:[RouteJSONValue]?
    let proposal_id:UUID?
    let proposal_digest,previous_graph_digest:String?
    let previous_revision:Int?
    let execution_authorized:Bool?
    let graph:RouteJSONValue?
}

struct GraphAdaptation:View {
    let api:NativeAPI
    let workspace,actor,root:UUID
    let accepted:(Data,String)->Void
    @State private var snapshot:AdaptiveView?
    @State private var clarification=""
    @State private var target=""
    @State private var consent:String?
    @State private var busy=false
    @State private var uncertain=false
    @State private var notice=""
    @State private var epoch=UUID()

    var body:some View {
        DisclosureGroup("Adaptive plans, alternatives and immutable history") {
            Text("Alternative proposals change plan structure. Acceptance grants no inference, private-context transfer, media processing or external-action permission. New operations retain their independent exact review.")
            Button("Read current adaptation state") { Task { await send("graph_adaptation") } }
            Text(notice)
            if let current=snapshot {
                Text("State: "+current.state+" · Graph revision \(current.graph_revision)")
                Text("Objective: "+root.uuidString+" · Current graph: "+current.graph_digest).textSelection(.enabled)
                if let observation=current.observation {
                    if let blockers=observation.neural_replacement_blockers { Text("Neural replacement: "+blockers.displayed) }
                    Text("Observation: "+observation.digest).textSelection(.enabled)
                    Text("Current activation blockers").font(.headline)
                    if observation.activation_blockers.isEmpty { Text("No activation blocker was reported in this snapshot. Acceptance rechecks current state.") }
                    ForEach(observation.activation_blockers,id:\.self) { Text($0.replacingOccurrences(of:"_",with:" ")) }
                    DisclosureGroup("Observed dependencies, attempts, capabilities and budgets") {
                        ForEach(Array(observation.nodes.enumerated()),id:\.offset) { _,node in Text(node.displayed).textSelection(.enabled) }
                        Text(observation.capabilities.displayed).textSelection(.enabled)
                        Text(observation.budget.displayed).textSelection(.enabled)
                        ForEach(Array(observation.released_evidence.enumerated()),id:\.offset) { _,value in Text(value.displayed).textSelection(.enabled) }
                    }
                }
                Picker("Alternative target",selection:$target) {
                    let tasks=current.plan?["tasks"]?.arrayValue ?? []
                    let finalId=tasks.last?["id"]?.stringValue ?? "finish"
                    Text("Evaluate complete current graph").tag("")
                    ForEach(Array(tasks.enumerated()),id:\.offset) { _,node in
                        if let id=node["id"]?.stringValue { Text(id+" · "+(id==finalId ? "Final synthesis" : (node["action"]?.stringValue ?? ""))).tag(id) }
                    }
                }.disabled(uncertain).onChange(of:target) { _ in consent=nil;clarification="" }
                if target=="work_1",current.graph_revision==1 {
                    TextField("Pending interpretation answer (optional)",text:$clarification)
                        .disabled(uncertain || busy)
                }
                Button("Propose an alternative or continue a limited final") { Task { await send("propose_revision") } }
                    .disabled(uncertain || current.state != "bound" || current.graph_revision>=8)
                if (current.proposals ?? []).isEmpty { Text("No retained alternative proposals.") }
                ForEach(current.proposals ?? []) { proposal in
                    DisclosureGroup("Revision \(proposal.revision) · "+proposal.reason.replacingOccurrences(of:"_",with:" ")+" · "+proposal.status.replacingOccurrences(of:"_",with:" ")) {
                        Text("Proposal: "+proposal.id.uuidString+" · Created: "+proposal.created_at+" · Expires: "+proposal.expires_at).textSelection(.enabled)
                        Text("Previous graph: "+proposal.previous_graph_digest+" · Proposed graph: "+proposal.new_graph_digest+" · Proposal digest: "+proposal.digest).textSelection(.enabled)
                        Text("Changed: "+proposal.changed_nodes.joined(separator:", ")+" · Added: "+proposal.added_nodes.joined(separator:", ")+" · Removed: "+proposal.removed_nodes.joined(separator:", "))
                        if let binding=proposal.continuation {
                            Text("Continue from this released part under a separate approval")
                            Text(binding.displayed).textSelection(.enabled)
                        }
                        if let value=proposal.proposing_agent { Text("Proposing agent: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.dependencies { Text("Dependencies: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.capability_requirements { Text("Capability requirements: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.neural_replacements { Text("Neural release and replacement budget: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.replacement_attempts { Text("Attempt replacement lineage: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.alternatives { Text("Proposed model alternatives: "+value.displayed).textSelection(.enabled) }
                        if let value=proposal.released_evidence { Text("Released evidence: "+value.displayed).textSelection(.enabled) }
                        Text("Authorization state: "+proposal.authorization_state.displayed).textSelection(.enabled)
                        if proposal.partial_result==true { Text("This proposal explicitly retains a partial-result outcome.") }
                        DisclosureGroup("Complete proposed plan") {
                            if let plan=proposal.plan { Text(plan.displayed).textSelection(.enabled) }
                            else { Text("The private plan payload was erased. Its immutable identity remains in history.") }
                        }
                        Toggle("Accept this exact plan revision, graph digest and immutable attempt replacements. Execution permissions remain separate",isOn:Binding(
                            get:{consent==proposal.digest},set:{consent=$0 ? proposal.digest : nil})).disabled(!eligible(proposal,current))
                        if proposal.neural_replacements != nil && proposal.status=="review_required" {
                            Button("Reject neural replacement",role:.destructive) { Task { await send("reject_revision",proposal:proposal) } }
                                .disabled(busy || uncertain)
                        }
                        Button("Confirm this exact plan revision") { Task { await send("accept_revision",proposal:proposal) } }
                            .disabled(!eligible(proposal,current) || consent != proposal.digest)
                    }
                }
                DisclosureGroup("Immutable accepted revision history (\((current.history ?? []).count))") {
                    ForEach(Array((current.history ?? []).enumerated()),id:\.offset) { _,revision in Text(revision.displayed).textSelection(.enabled) }
                }
            }
        }.disabled(busy).onDisappear { invalidate() }.onChange(of:workspace) { _ in invalidate() }
            .onChange(of:actor) { _ in invalidate() }.onChange(of:root) { _ in invalidate() }
    }

    private func eligible(_ proposal:AdaptiveProposal,_ current:AdaptiveView)->Bool {
        !uncertain && proposal.status=="review_required" && proposal.plan != nil &&
            proposal.previous_revision==current.graph_revision && proposal.previous_graph_digest==current.graph_digest &&
            proposal.observation_digest==current.observation?.digest && current.observation?.activation_blockers.isEmpty==true
    }
    private func invalidate() { epoch=UUID();snapshot=nil;target="";clarification="";consent=nil;busy=false;uncertain=false;notice="" }
    private func validate(_ proposal:AdaptiveProposal) throws {
        guard proposal.workspace_id==workspace,proposal.actor_id==actor,proposal.root_id==root,
              (1...7).contains(proposal.previous_revision),proposal.revision==proposal.previous_revision+1,
              [proposal.digest,proposal.previous_graph_digest,proposal.new_graph_digest,proposal.observation_digest].allSatisfy({$0.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}),
              ["review_required","accepted","expired","erased","superseded","observation_changed","rejected"].contains(proposal.status),
              proposal.authorization_state["plan_only"]?.boolValue==true,
              proposal.status != "review_required" || proposal.plan != nil else { throw APIError.invalidResponse }
    }
    @MainActor private func call(_ body:[String:Any]) async throws->AdaptiveView {
        let data=try await api.templateCommand(workspace,actor,"routes",body)
        let result=try JSONDecoder().decode(AdaptiveView.self,from:data)
        guard result.workspace_id==workspace,result.actor_id==actor,result.id==root,
              (1...8).contains(result.graph_revision),result.graph_digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw APIError.invalidResponse }
        if result.operation=="graph_adaptation" {
            guard let proposals=result.proposals,let history=result.history,proposals.count<=16,history.count<=8,
                  Set(proposals.map(\.id)).count==proposals.count else { throw APIError.invalidResponse }
            for proposal in proposals { try validate(proposal) }
            if result.state=="bound" {
                guard let observation=result.observation,observation.graph_revision==result.graph_revision,
                      observation.graph_digest==result.graph_digest,
                      observation.digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                      let tasks=result.plan?["tasks"]?.arrayValue,(2...15).contains(tasks.count),observation.nodes.count==tasks.count else { throw APIError.invalidResponse }
            }
        }
        return result
    }
    @MainActor private func send(_ operation:String,proposal:AdaptiveProposal?=nil) async {
        guard !busy else { return }
        let previous=snapshot,requestEpoch=epoch
        if operation != "graph_adaptation" { guard let previous,previous.state=="bound",!uncertain else { return } }
        if operation=="accept_revision" {
            guard let previous,let proposal,consent==proposal.digest,eligible(proposal,previous),
                  previous.proposals?.contains(where:{$0.id==proposal.id && $0.digest==proposal.digest})==true else { return }
        }
        if operation=="reject_revision" {
            guard let previous,let proposal,proposal.neural_replacements != nil,proposal.status=="review_required",
                  previous.proposals?.contains(where:{$0.id==proposal.id && $0.digest==proposal.digest})==true else { return }
        }
        busy=true;consent=nil;notice="Reading or updating immutable plan history…"
        defer { if epoch==requestEpoch { busy=false } }
        do {
            guard try await api.approvalIdentity()==actor,epoch==requestEpoch,!Task.isCancelled else { throw APIError.denied }
            var body:[String:Any]=["operation":operation,"id":root.uuidString.lowercased()]
            if operation != "graph_adaptation",let previous { body["graph_root"]=root.uuidString.lowercased();body["graph_digest"]=previous.graph_digest }
            if operation=="propose_revision",target=="work_1",!clarification.isEmpty {
                body["interpretation_clarification"]=clarification
            }
            if operation=="propose_revision",!target.isEmpty { body["graph_node"]=target }
            if (operation=="accept_revision" || operation=="reject_revision"),let proposal { body["proposal_id"]=proposal.id.uuidString.lowercased();body["proposal_digest"]=proposal.digest;body["consent"]=true }
            let result=try await call(body)
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            guard result.operation==operation,try await api.approvalIdentity()==actor else { throw APIError.invalidResponse }
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            if operation=="accept_revision",let proposal {
                guard result.proposal_id==proposal.id,result.proposal_digest==proposal.digest,result.state=="accepted",result.execution_authorized==false,
                      result.previous_graph_digest==proposal.previous_graph_digest,result.previous_revision==proposal.previous_revision,
                      result.graph_digest==proposal.new_graph_digest,result.graph_revision==proposal.revision,
                      let graph=result.graph,graph["id"]?.stringValue==root.uuidString.lowercased(),
                      graph["workspace_id"]?.stringValue==workspace.uuidString.lowercased(),graph["actor_id"]?.stringValue==actor.uuidString.lowercased(),
                      graph["state"]?.stringValue=="bound",let digest=graph["graph_digest"]?.stringValue,
                      digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                      let nodes=graph["nodes"]?.arrayValue,(2...15).contains(nodes.count) else { throw APIError.invalidResponse }
                uncertain=false
                accepted(try JSONEncoder().encode(graph),"Plan revision \(proposal.revision) confirmed from proposal "+proposal.id.uuidString+". Execution permissions remain separate; current graph state is refreshed.")
            } else if operation=="reject_revision",let proposal {
                guard result.state=="rejected",result.execution_authorized==false,result.proposal_id==proposal.id,
                      result.proposal_digest==proposal.digest,result.graph_digest==previous?.graph_digest else { throw APIError.invalidResponse }
                let refreshed=try await call(["operation":"graph_adaptation","id":root.uuidString.lowercased()])
                guard epoch==requestEpoch,!Task.isCancelled,refreshed.operation=="graph_adaptation",
                      try await api.approvalIdentity()==actor else { throw APIError.invalidResponse }
                snapshot=refreshed;uncertain=false;notice="Neural replacement proposal rejected."
            } else if operation=="propose_revision" {
                guard result.graph_digest==previous?.graph_digest,result.graph_revision==previous?.graph_revision,
                      ["review_required","no_safe_alternative"].contains(result.state) else { throw APIError.invalidResponse }
                if result.state=="review_required" {
                    guard let proposal=result.proposal else { throw APIError.invalidResponse }
                    try validate(proposal)
                    guard proposal.previous_graph_digest==previous?.graph_digest,proposal.previous_revision==previous?.graph_revision else { throw APIError.invalidResponse }
                } else if result.proposal != nil { throw APIError.invalidResponse }
                let refreshed=try await call(["operation":"graph_adaptation","id":root.uuidString.lowercased()])
                guard epoch==requestEpoch,!Task.isCancelled else { return }
                guard refreshed.operation=="graph_adaptation",try await api.approvalIdentity()==actor else { throw APIError.invalidResponse }
                guard epoch==requestEpoch,!Task.isCancelled else { return }
                snapshot=refreshed;uncertain=false;target=""
                notice=result.state=="no_safe_alternative" ? "No safe alternative was found under current evidence, capabilities and resources. Current observations are refreshed." : "Immutable alternative proposal recorded. Review its full changes before accepting the plan."
            } else { snapshot=result;uncertain=false;target="";notice="Authoritative observations, proposals and immutable revision history loaded." }
        } catch {
            let currentActor=try? await api.approvalIdentity()
            if epoch==requestEpoch {
                if currentActor != actor { snapshot=nil }
                if operation != "graph_adaptation" { uncertain=true }
                notice="Adaptation request is unconfirmed or the graph changed. Read current revision history before another change; no retry was sent."
            }
        }
    }
}

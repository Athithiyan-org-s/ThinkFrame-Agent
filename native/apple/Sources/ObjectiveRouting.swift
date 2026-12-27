import SwiftUI

indirect enum RouteJSONValue: Codable {
    case object([String:RouteJSONValue]), array([RouteJSONValue]), string(String), number(Decimal), bool(Bool), null

    init(from decoder: Decoder) throws {
        let value=try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item=try? value.decode(Bool.self) { self = .bool(item) }
        else if let item=try? value.decode(String.self) { self = .string(item) }
        else if let item=try? value.decode(Decimal.self) { self = .number(item) }
        else if let item=try? value.decode([RouteJSONValue].self) { self = .array(item) }
        else { self = .object(try value.decode([String:RouteJSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value=encoder.singleValueContainer()
        switch self {
        case .object(let item): try value.encode(item)
        case .array(let item): try value.encode(item)
        case .string(let item): try value.encode(item)
        case .number(let item): try value.encode(item)
        case .bool(let item): try value.encode(item)
        case .null: try value.encodeNil()
        }
    }
    subscript(_ key:String) -> RouteJSONValue? {
        if case .object(let values)=self { return values[key] };return nil
    }
    var stringValue:String? { if case .string(let value)=self { return value };return nil }
    var boolValue:Bool? { if case .bool(let value)=self { return value };return nil }
    var arrayValue:[RouteJSONValue]? { if case .array(let value)=self { return value };return nil }
    var displayed:String {
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        guard let data=try? encoder.encode(self),let text=String(data:data,encoding:.utf8) else { return "Unavailable" }
        return text
    }
}

private struct RouteReport: Decodable {
    struct Candidate: Decodable {
        let model, provider, state, reason: String
        let decision, prompt, destination, health, allocation: String?
        let context, slots, remaining, input_bound, max_output: Int?
        let context_state: String?
        let context_input_bound, context_output_reserved, context_remaining, registered_output_ceiling: Int?
        let context_profile: ContextProfile?
        let model_review, prompt_measurement: RouteJSONValue?
        struct ContextProfile: Decodable {
            let engine: String
            let advertised, configured, loaded, effective, slots: Int
        }
        let deployment: Deployment?
        struct Deployment: Decodable {
            let device_identity, revision, artifact_digest, engine: String
        }
    }
    struct Capability: Decodable { let name, state, reason: String }
    struct Entry: Decodable, Identifiable {
        let id: UUID
        let model, state, created_at, available_at: String
        let source_id, root_id: UUID?
        let revision: Int?
        struct Budget:Decodable { let stopped_at:String?; let graph_requested:Bool? }
        let budget:Budget?
    }
    struct MediaRoute: Codable, Hashable, Identifiable {
        var id: String { digest + ":" + revision + ":" + device }
        let workspace,model,revision,digest,family,device: String
        let memory_mib: Int
        let speech_model,speech_revision,speech_digest,speech_device: String?
    }
    struct MediaSource: Decodable, Identifiable {
        var id: String { token }
        let title,mime: String
        let size: Int
        let token: String
        let object: UUID
    }
    struct MediaSelection: Decodable {
        let route: MediaRoute
        let source: MediaSource?
        let caption: MediaSource?
        let prompt: String
        let seed: Int
        let source_sha256, caption_sha256: String?
        let execution_contract: RouteJSONValue?
    }
    struct Cancellation: Decodable { let node,job_id,state:String }
    struct GraphNode: Decodable, Identifiable {
        struct Condition:Decodable { let node,field,op:String; let value:String? }
        let id, action, objective, state: String
        let after: [String]
        let max_output: Int
        let ready: Bool
        let pending_continuation: Bool?
        let job_id: UUID?
        let tool, input, family, prompt: String?
        let seed: Int?
        let when: Condition?
        let skipped_dependencies, unavailable_dependencies: [String]?
        let pending_dependencies, uncertain_dependencies: [String]?
        let blocked_reason, execution_state, erased_attempt_state: String?
        let attempt_erased: Bool?
        let auto_authorized, cancellation_requested, grant_revocable: Bool?
        let auto_authorization_state, authorization_status, execution_status: String?
        let status_label, status_reason, join_notice: String?
        let join_overflow: Bool?
        let neural_execution: NeuralExecutionFacts?
        let neural_replacement_reason: String?

        var authorizationLabel: String {
            routeStateLabel(authorization_status ?? auto_authorization_state ?? "not_authorized")
        }
        var progressLabel: String { status_label ?? routeStateLabel(execution_status ?? state) }
    }
    let graph_digest: String?
    let graph_revision: Int?
    let graph_root: UUID?
    let graph_node: String?
    let graph_nodes: [String]?
    let operation: String?
    let node: GraphNode?
    let signal: String?
    let operation_kind: String?
    let media_routes: [MediaRoute]?
    let media_sources: [MediaSource]?
    let caption_sources: [MediaSource]?
    let requires_source: Bool?
    let selection: MediaSelection?
    let cancellations: [Cancellation]?
    let cancelled_nodes: [String]?
    let objective_state, reconciliation_reason, final_node_id: String?
    struct AuthorizationOverview: Decodable {
        let state: String
        let pending_nodes, current_grants, nodes_requiring_review: Int
    }
    let objective_waits: [String]?
    let authorization_overview: AuthorizationOverview?
    struct SynthesisPart: Decodable {
        let manifest_digest: String?
        let node, job_id, text, finish_reason: String
        let prompt_tokens, completion_tokens: Int
    }
    let missing_citations: [String]?
    let citation_review: [String]?
    let synthesis_parts: [SynthesisPart]?
    let synthesis_history_unavailable: Bool?
    let execution_history_erased, omitted_work, synthesis_output_limited: Bool?
    let nodes: [GraphNode]?
    let workspace_id, actor_id, id: UUID
    let decision, state, strategy, reason: String?
    let routes: [Candidate]?
    let capabilities: [Capability]?
    let history: [Entry]?
}

private struct GraphGrantReceipt: Decodable {
    let workspace_id,actor_id,id,graph_root: UUID
    let graph_node,graph_digest,decision,operation_kind,provider,grant_digest,authorization_state,expires_at: String
    let graph: RouteReport
}

private struct PendingGraphAction: Identifiable {
    let id = UUID()
    let operation: String
    let workspace, actor, root: UUID
    let node, digest, action, objective: String
    let tool, input, family, prompt: String?
    let seed: Int?
    let after: [String]

    init(operation: String, snapshot: RouteReport, node: RouteReport.GraphNode, digest: String) {
        self.operation=operation;workspace=snapshot.workspace_id;actor=snapshot.actor_id;root=snapshot.id
        self.node=node.id;self.digest=digest;action=node.action;objective=node.objective
        tool=node.tool;input=node.input;family=node.family;prompt=node.prompt;seed=node.seed;after=node.after
    }

    var isCancellation: Bool { operation=="cancel_node" || operation=="cancel_branch" }
    var title: String {
        switch operation {
        case "authorize_nodes": return "Authorize exact node"
        case "revoke_node_authorization": return "Revoke node authorization"
        case "cancel_branch": return "Cancel graph branch"
        default: return "Cancel graph node"
        }
    }
    var explanation: String {
        switch operation {
        case "authorize_nodes":
            return "Allow this fixed input to run when its approved dependencies and resources are ready. This grants no model, media or external-action permission."
        case "revoke_node_authorization":
            return "Revoke this node's automatic authorization for this exact graph. Work already admitted may require cancellation or reconciliation."
        case "cancel_branch":
            return "Cancel this node and its dependent branch, including work awaiting admission. Final synthesis remains available for other eligible released evidence unless it is the selected node. In-flight work may still settle or require reconciliation."
        default:
            return "Cancel this exact node, including work awaiting admission, and revoke its automatic authorization. In-flight work may still settle or require reconciliation."
        }
    }
}

private func routeStateLabel(_ state: String) -> String {
    switch state {
    case "none", "not_authorized": return "Not authorized"
    case "authorized": return "Authorized"
    case "revoked": return "Revoked"
    case "waiting_for_dependencies": return "Waiting for dependencies"
    case "waiting_for_resources": return "Waiting for resources"
    case "awaiting_additional_approval", "awaiting_authorization", "awaiting_approval": return "Awaiting additional approval"
    case "queued": return "Queued"
    case "running": return "Running"
    case "released": return "Released"
    case "failed": return "Failed"
    case "cancelled": return "Cancelled"
    case "reconciliation_required", "awaiting_reconciliation": return "Reconciliation required"
    default: return state.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct ObjectiveRouting: View {
    let api: NativeAPI
    let workspace: UUID
    @State private var objective = ""
    @State private var joinReleased = false
    @State private var graphOutline = false
    @State private var reviewedBody: [String:Any]?
    @State private var reviewedChannel = "routes"
    @State private var source = ""
    @State private var stopping:UUID?
    @State private var preference = "local"
    @State private var ceiling = ""
    @State private var output = 256
    @State private var seconds = 300
    @State private var mediaCompletionSeconds = 3060
    @State private var delay = 0
    @State private var busy = false
    @State private var report: RouteReport?
    @State private var notice = ""
    @State private var selectedMediaRoute = ""
    @State private var selectedMediaSource = ""
    @State private var selectedCaptionSource = ""
    @State private var pendingGraphAction: PendingGraphAction?
    @State private var graphCancellationReceipt: RouteReport?
    @State private var graphGrantReceipt: GraphGrantReceipt?
    @State private var inferenceConsents: Set<String> = []
    @State private var transferConsents: Set<String> = []
    @State private var mediaConsent = false
    @State private var requestEpoch = UUID()

    var body: some View {
        Form {
            ObjectiveIntake(api: api, workspace: workspace).id(workspace)
            if let snapshot = report {
                Button("Change objective or route") { invalidateReview() }
                if let strategy = snapshot.strategy { Text(strategy + " · " + (snapshot.reason ?? "")) }
                if let receipt=graphGrantReceipt,receipt.graph_root==snapshot.id {
                    Section("Confirmed "+receipt.operation_kind+" authorization") {
                        Text("Authorization: "+routeStateLabel(receipt.authorization_state)+" · Provider: "+receipt.provider)
                        Text("Request: "+receipt.id.uuidString+" · Node: "+receipt.graph_node).textSelection(.enabled)
                        Text("Expires: "+receipt.expires_at)
                        Text("Reviewed graph: "+receipt.graph_digest+" · Review: "+receipt.decision+" · Grant: "+receipt.grant_digest).textSelection(.enabled)
                        Text("This authorization permits only the reviewed operation. Current admission, job identity and execution state appear in the refreshed graph.")
                        if receipt.graph_digest != snapshot.graph_digest {
                            Text("The graph revision changed after this review. This receipt belongs to the reviewed revision; the current graph shows its own authorization state.")
                        }
                    }
                }
                if let nodes=snapshot.nodes {
                    RootResources(api:api,workspace:workspace,actor:snapshot.actor_id,root:snapshot.id,graphDigest:snapshot.graph_digest)
                        .id(snapshot.id.uuidString+":"+(snapshot.graph_digest ?? ""))
                    if snapshot.state=="bound" {
                        GraphAdaptation(api:api,workspace:workspace,actor:snapshot.actor_id,root:snapshot.id,accepted:{data,message in
                            guard let graph=try? JSONDecoder().decode(RouteReport.self,from:data),graph.id==snapshot.id,
                                  graph.workspace_id==workspace,graph.actor_id==snapshot.actor_id,graph.state=="bound" else {
                                notice="The accepted revision could not be displayed. Refresh the current graph before another action.";return
                            }
                            report=graph;graphGrantReceipt=nil;notice=message
                        }).id("adapt:"+snapshot.id.uuidString+":"+(snapshot.graph_digest ?? ""))
                    }
                    Section("Reviewed graph · "+(snapshot.state ?? "")+" · objective "+(snapshot.objective_state ?? "not reported")) {
                        if let revision=snapshot.graph_revision { Text("Graph revision \(revision)") }
                        Text("Binding a plan grants no execution permission. You may separately authorize the displayed fixed input of a pure tool or knowledge node. Model and media operations need their own exact review.")
                        if let authority=snapshot.authorization_overview {
                            Text("Authorization: "+routeStateLabel(authority.state)+". Current grants: \(authority.current_grants) of \(authority.pending_nodes) pending nodes; exact review required: \(authority.nodes_requiring_review).")
                        }
                        if let waits=snapshot.objective_waits, !waits.isEmpty {
                            Text("Current branch waits (may overlap): "+waits.map { routeStateLabel($0) }.joined(separator: "; ")+".")
                        }
                        if let reason=snapshot.reconciliation_reason {
                            Text("Reconciliation: "+routeStateLabel(reason)+". Uncertain attempts cannot be replayed.")
                        }
                        if snapshot.execution_history_erased==true { Text("Some retained attempts were erased. Historical states do not establish current execution or released evidence.") }
                        if snapshot.omitted_work==true { Text("Some original work was omitted or unavailable.") }
                        if snapshot.synthesis_history_unavailable==true { Text("Prior release unavailable. Continuation blocked.") }
                        SourceReferences(lines: snapshot.citation_review)
                        if snapshot.citation_review == nil, let missing=snapshot.missing_citations, !missing.isEmpty {
                            Text("Missing source citations · "+missing.joined(separator:", "))
                        }
                        ForEach(snapshot.synthesis_parts ?? [],id:\.job_id) { part in
                            DisclosureGroup("\(part.node) · \(part.finish_reason) · \(part.prompt_tokens) input and \(part.completion_tokens) output tokens") {
                                Text(part.text).textSelection(.enabled)
                                if let digest=part.manifest_digest { Text("Manifest SHA-256 "+digest).textSelection(.enabled) }
                                Text("Receipt "+part.job_id).font(.caption)
                            }
                        }
                        if snapshot.synthesis_output_limited==true { Text("Final synthesis reached its output token limit. In adaptive plans, select Final synthesis and propose a continuation. Accept the plan, then review the new local model, token budget and resources before authorizing.") }
                        ForEach(nodes) { node in
                            let finalNode = node.id == (snapshot.final_node_id ?? "finish")
                            Text(node.id+" · "+(finalNode ? "Final synthesis" : node.action)+" · "+node.progressLabel)
                            Text("Authorization: "+node.authorizationLabel)
                            Text(node.objective).textSelection(.enabled)
                            Text("Dependencies: "+(node.after.isEmpty ? "Planner release" : node.after.joined(separator:", ")))
                            if let condition=node.when {
                                Text("Condition: "+condition.field+" "+condition.op+" "+(condition.value ?? "")+" from "+condition.node)
                            }
                            if let tool=node.tool { Text("Tool: "+tool) }
                            if let input=node.input { Text(input).textSelection(.enabled) }
                            if node.action=="media" {
                                if let job=node.job_id { Text(node.neural_execution?.label(job:job) ?? "Independent process release information unavailable.") }
                                if let reason=node.neural_replacement_reason {
                                    Text("Neural replacement: "+reason.replacingOccurrences(of:"_",with:" "))
                                }
                                if let family=node.family { Text("Media family: "+family) }
                                if let prompt=node.prompt { Text(prompt).textSelection(.enabled) }
                                if let seed=node.seed { Text("Seed: "+String(seed)) }
                            }
                            if let skipped=node.skipped_dependencies,!skipped.isEmpty { Text("Skipped: "+skipped.joined(separator:", ")) }
                            if let unavailable=node.unavailable_dependencies,!unavailable.isEmpty { Text("Unavailable: "+unavailable.joined(separator:", ")) }
                            if let pending=node.pending_dependencies,!pending.isEmpty { Text("Pending: "+pending.joined(separator:", ")) }
                            if let uncertain=node.uncertain_dependencies,!uncertain.isEmpty { Text("Uncertain: "+uncertain.joined(separator:", ")) }
                            if node.attempt_erased==true {
                                Text("Erased attempt · Historical state: "+(node.erased_attempt_state ?? "unknown")+". No current job or reusable result.")
                            } else if let state=node.execution_state { Text("Execution: "+state) }
                            if let message=node.join_notice { Text(verbatim: message) }
                            if let reason=node.status_reason ?? node.blocked_reason { Text(reason) }
                            if node.cancellation_requested==true { Text("Cancellation requested") }
                            if snapshot.state=="bound", let proof=snapshot.graph_digest {
                                if (node.grant_revocable ?? node.auto_authorized)==true {
                                    Button("Revoke node authorization",role:.destructive) {
                                        pendingGraphAction=PendingGraphAction(operation:"revoke_node_authorization",snapshot:snapshot,node:node,digest:proof)
                                    }
                                } else if node.attempt_erased != true,node.auto_authorized != true,node.job_id==nil,node.cancellation_requested != true,node.state != "cancelled",
                                          (node.action=="tool" || node.action=="knowledge"),node.tool != nil,node.input != nil {
                                    Button("Authorize this exact fixed input") {
                                        pendingGraphAction=PendingGraphAction(operation:"authorize_nodes",snapshot:snapshot,node:node,digest:proof)
                                    }
                                }
                                if node.attempt_erased != true,node.cancellation_requested != true,node.state != "cancelled",
                                   node.job_id==nil || node.state=="queued" || node.state=="running" {
                                    Button(node.pending_continuation==true ? "Decline continuation and cancel node" : "Cancel node",role:.destructive) {
                                        pendingGraphAction=PendingGraphAction(operation:"cancel_node",snapshot:snapshot,node:node,digest:proof)
                                    }
                                }
                                if !finalNode {
                                    Button("Cancel graph branch",role:.destructive) {
                                        pendingGraphAction=PendingGraphAction(operation:"cancel_branch",snapshot:snapshot,node:node,digest:proof)
                                    }
                                }
                            }
                            if let job=node.job_id { Text(job.uuidString).textSelection(.enabled) }
                            if node.ready,node.join_overflow != true,node.attempt_erased != true,node.cancellation_requested != true,node.state != "cancelled",let proof=snapshot.graph_digest {
                                Button(node.action=="tool" || node.action=="knowledge" ? "Review exact tool node" : "Preview exact node route") {
                                    selectedMediaRoute="";selectedMediaSource="";selectedCaptionSource=""
                                    Task { await send("preview", graphRoot:snapshot.id, node:node.id, planDigest:proof) }
                                }
                            }
                        }
                        if snapshot.state=="review",let proof=snapshot.graph_digest {
                            Button("Bind this reviewed plan (no inference)") {
                                Task { await send("bind_graph",root:snapshot.id,planDigest:proof) }
                            }
                        }
                        Button("Refresh graph") { Task { await send("graph",root:snapshot.id) } }
                    }
                }
                if snapshot.strategy=="graph",snapshot.operation_kind=="tool",let node=snapshot.node,
                   let graphRoot=snapshot.graph_root,let graphNode=snapshot.graph_node,
                   let proof=snapshot.graph_digest {
                    Section("Review exact graph tool or knowledge node") {
                        Text(snapshot.signal ?? "A separate approval is required.")
                        Text(node.objective).textSelection(.enabled)
                        Text("Action: "+node.action+" · "+(node.tool ?? ""))
                        if let input=node.input { Text(input).textSelection(.enabled) }
                        Text("Dependencies: "+node.after.joined(separator:", "))
                        if let decision=snapshot.decision {
                            Button("Approve and run this exact node") {
                                Task { await send("submit",decision) }
                            }
                        }
                    }
                }
                if let receipt=graphCancellationReceipt,receipt.id==snapshot.id {
                    Section("Cancellation receipts") {
                        Text("Selected nodes: "+(receipt.cancelled_nodes ?? []).joined(separator:", "))
                        Text("Reviewed graph: "+(receipt.graph_digest ?? "")).textSelection(.enabled)
                        ForEach(receipt.cancellations ?? [],id:\.job_id) { item in
                            Text(item.node+" · "+item.state+" · "+item.job_id)
                        }
                        Button("Refresh graph after cancellation") {
                            Task { await send("graph",root:snapshot.id) }
                        }
                    }
                }
                if snapshot.strategy=="graph",snapshot.operation_kind=="media",
                   let node=snapshot.node,let root=snapshot.graph_root,
                   let graphNode=snapshot.graph_node,let proof=snapshot.graph_digest {
                    Section("Review registered media operation") {
                        Text(snapshot.signal ?? "Select an approved deployment and private source.")
                        Text(node.objective).textSelection(.enabled)
                        Text("Family: "+(node.family ?? "")+" · Operation: "+(node.prompt ?? "")+" · Seed: "+String(node.seed ?? 0))
                        Text("Dependencies: "+node.after.joined(separator:", "))
                        if snapshot.state=="eligible",let decision=snapshot.decision,let selection=snapshot.selection {
                            Text("Deployment: "+selection.route.model+" · "+selection.route.revision+" · "+selection.route.device)
                            Text("Source: "+(selection.source?.title ?? "No source (generation)"))
                            Text("Caption sidecar: "+(selection.caption?.title ?? "None"))
                            Text("Artifact: "+selection.route.digest+" · Memory ceiling: "+String(selection.route.memory_mib)+" MiB").textSelection(.enabled)
                            Text("Prompt: "+selection.prompt+" · Seed: "+String(selection.seed)).textSelection(.enabled)
                            if node.prompt=="captions-stream",let window=reviewedBody?["media_completion_seconds"] as? Int {
                                Text("Reviewed streaming completion window: \(window) seconds. The exact execution contract binds the source ranges and separate resource ceilings.")
                            }
                            Text("Objective: "+root.uuidString+" · Node: "+graphNode+" · Graph: "+proof).textSelection(.enabled)
                            if let source=selection.source {
                                Text("Source identity/version: "+source.object.uuidString+" · "+source.token+" · SHA-256: "+(selection.source_sha256 ?? "unavailable")).textSelection(.enabled)
                            }
                            if let caption=selection.caption {
                                Text("Caption identity/version: "+caption.object.uuidString+" · "+caption.token+" · SHA-256: "+(selection.caption_sha256 ?? "unavailable")).textSelection(.enabled)
                            }
                            if let contract=selection.execution_contract {
                                DisclosureGroup("Exact media execution contract") { Text(contract.displayed).textSelection(.enabled) }
                            }
                            Toggle("Authorize only this exact model, artifact, device, sources, parameters, output constraints and resource ceiling until the displayed expiry",isOn:$mediaConsent)
                            Text("The controller may admit this operation when its dependencies and resources are ready.")
                            Button("Authorize this exact media operation") {
                                Task { await send("submit",decision) }
                            }.disabled(!mediaConsent)
                            Button("Change media selection") {
                                Task { await send("preview",graphRoot:root,node:graphNode,planDigest:proof,requestID:snapshot.id) }
                            }
                        } else {
                            if node.prompt=="captions-stream" {
                                Stepper("Streaming completion window \(mediaCompletionSeconds) seconds",value:$mediaCompletionSeconds,in:60...3060,step:60)
                                Text("This separate window applies only to the reviewed PCM stream. The backend requires enough time for every bounded source range and final publication; existing model and media deadlines keep their own limits.")
                            }
                            Picker("Registered deployment",selection:$selectedMediaRoute) {
                                Text("Choose a registered deployment").tag("")
                                ForEach(snapshot.media_routes ?? []) { route in
                                    Text(route.model+" · "+route.revision+" · "+route.device+" · "+String(route.memory_mib)+" MiB").tag(route.id)
                                }
                            }
                            if snapshot.requires_source==true {
                                Picker("Private source version",selection:$selectedMediaSource) {
                                    Text("Choose a private source").tag("")
                                    ForEach(snapshot.media_sources ?? []) { source in
                                        Text(source.title+" · "+source.mime+" · "+String(source.size)+" bytes").tag(source.token)
                                    }
                                }
                            }
                            if !(snapshot.caption_sources ?? []).isEmpty {
                                Picker("Optional caption sidecar",selection:$selectedCaptionSource) {
                                    Text("No caption sidecar").tag("")
                                    ForEach(snapshot.caption_sources ?? []) { source in
                                        Text(source.title+" · "+source.mime+" · "+String(source.size)+" bytes").tag(source.token)
                                    }
                                }
                            }
                            Button("Preview exact media selection") {
                                guard let route=(snapshot.media_routes ?? []).first(where:{$0.id==selectedMediaRoute}) else { return }
                                if snapshot.requires_source==true && selectedMediaSource.isEmpty { return }
                                Task {
                                    await send("preview",graphRoot:root,node:graphNode,planDigest:proof,
                                        requestID:snapshot.id,mediaRoute:route,
                                        mediaSource:selectedMediaSource.isEmpty ? nil : selectedMediaSource,
                                        mediaCaptionSource:selectedCaptionSource.isEmpty ? nil : selectedCaptionSource)
                                }
                            }.disabled(selectedMediaRoute.isEmpty || (snapshot.requires_source==true && selectedMediaSource.isEmpty))
                        }
                    }
                }
                ForEach(Array((snapshot.routes ?? []).filter{$0.provider != "local_tool"}.enumerated()), id: \.offset) { _, route in
                    Section(route.model) {
                        Text(route.state + " · " + route.reason)
                        if let allocation = route.allocation { Text(allocation) }
                        if let deployment = route.deployment {
                            Text([deployment.engine, deployment.revision, deployment.device_identity,
                                  deployment.artifact_digest, route.health ?? ""].joined(separator: " · "))
                        }
                        if route.provider=="local" {
                            Text("Context: "+(route.context_state ?? "unavailable"))
                            if let p=route.context_profile, let input=route.context_input_bound,
                               let reserved=route.context_output_reserved, let remaining=route.context_remaining,
                               let ceiling=route.registered_output_ceiling {
                                Text("Advertised \(p.advertised) · configured \(p.configured) · loaded \(p.loaded) · usable \(p.effective) tokens")
                                Text("Input bound \(input) · reserved output \(reserved) · remaining \(remaining) · registered output ceiling \(ceiling)")
                            }
                        } else if let n = route.context { Text("Context \(n) · Output \(route.max_output ?? output)") }
                        if let n = route.slots { Text("Configured slots \(n)") }
                        if let n = route.remaining { Text("Remaining requests \(n)") }
                        if let measurement=route.prompt_measurement {
                            DisclosureGroup("Loaded tokenizer measurement") { Text(measurement.displayed).textSelection(.enabled) }
                        }
                        if let digest = route.decision, let prompt = route.prompt {
                            Text(route.destination ?? "")
                            Text(prompt).textSelection(.enabled)
                            if let review=route.model_review {
                                DisclosureGroup("Exact operation, payload, evidence and resource contract") { Text(review.displayed).textSelection(.enabled) }
                            }
                            if route.provider=="gemini" {
                                Toggle("Authorize transfer of this complete displayed payload and evidence to this Gemini destination, including token counting",isOn:Binding(
                                    get:{transferConsents.contains(digest)},set:{allowed in
                                        if allowed {transferConsents.insert(digest)} else {transferConsents.remove(digest)}
                                    }))
                            }
                            Toggle("Authorize inference for this exact prompt, model, generation configuration and resource ceiling",isOn:Binding(
                                get:{inferenceConsents.contains(digest)},set:{allowed in
                                    if allowed {inferenceConsents.insert(digest)} else {inferenceConsents.remove(digest)}
                                }))
                            Button(snapshot.graph_root == nil ? "Submit this exact inference request" : "Authorize this exact model operation") {
                                Task { await send("submit", digest) }
                            }.disabled(!inferenceConsents.contains(digest) || route.provider=="gemini" && !transferConsents.contains(digest))
                        }
                    }
                }
                Section("Capabilities") {
                    ForEach(snapshot.capabilities ?? [], id: \.name) { Text($0.name + " · " + $0.state + " · " + $0.reason) }
                }
                Section("Recent decisions") {
                    ForEach(snapshot.history ?? []) { entry in
                        Text(entry.model + " · " + entry.state + " · " + entry.created_at)
                        Text("Eligible from "+entry.available_at)
                        Text(entry.id.uuidString).textSelection(.enabled)
                        if let root = entry.root_id {
                            Text("Root \(root.uuidString) · revision \(entry.revision ?? 0)").textSelection(.enabled)
                        }
                        if let root=entry.root_id,entry.budget?.graph_requested==true {
                            Button("Review graph") { Task { await send("graph",root:root) } }
                        }
                        if let root=entry.root_id,entry.budget?.stopped_at == nil {
                            if stopping==root {
                                Button("Confirm stopping all local and hosted branches",role:.destructive){
                                    Task { await send("stop",root:root) }
                                }
                                Button("Keep running"){ stopping=nil }
                            } else {
                                Button("Stop objective"){ stopping=root }
                            }
                        }
                        if entry.state == "succeeded" && entry.budget?.stopped_at == nil {
                            Button("Select source for a new preview") {
                                if preference == "hosted" { preference = "gemini" }
                                source = entry.id.uuidString.lowercased(); report = nil; objective = ""
                            }
                        }
                    }
                }
            } else {
                TextField("Objective", text: $objective)
                Toggle("Draft a private model-generated graph",isOn:$graphOutline)
                TextField("Routed run or workflow occurrence ID", text: $source)
                    .onChange(of: source) { value in if !value.isEmpty && preference == "hosted" { preference = "gemini" } }
                Picker("Route policy", selection: $preference) {
                    Text("Local only").tag("local")
                    Text("Both, prefer local").tag("auto")
                    Text("Both, prefer Gemini").tag("gemini")
                    if source.isEmpty { Text("Gemini only").tag("hosted") }
                }
                if !source.isEmpty && preference=="local" {
                    Toggle("Synthesize with up to three released sibling branches",isOn:$joinReleased)
                }
                Stepper("Output tokens \(output)", value: $output, in: 1...512)
                Stepper("Delay after approval \(delay) seconds",value:$delay,in:0...180,step:5)
                Stepper("Deadline including delay \(seconds) seconds", value: $seconds, in: 30...300, step: 5)
                TextField("Hosted ceiling for root or next allocation", text: $ceiling)
                Button("Preview exact request") { Task { await send("preview") } }.disabled(objective.isEmpty)
            }
            Button("Refresh history and capabilities") { Task { await send("history") } }
            Text(notice)
        }.disabled(busy).navigationTitle("Objective routing")
        .sheet(item:$pendingGraphAction) { pending in
            NavigationStack {
                Form {
                    Section(pending.title) {
                        Text(pending.node+" · "+pending.action)
                        Text(pending.objective).textSelection(.enabled)
                        Text("Dependencies: "+(pending.after.isEmpty ? "Planner release" : pending.after.joined(separator:", ")))
                        Text(pending.explanation)
                    }
                    if pending.action=="tool" || pending.action=="knowledge" {
                        Section("Exact fixed input") {
                            if let tool=pending.tool { Text("Tool: "+tool) }
                            if let input=pending.input { Text(input.isEmpty ? "Empty input" : input).textSelection(.enabled) }
                        }
                    }
                    if pending.action=="media" {
                        Section("Exact media operation") {
                            if let family=pending.family { Text("Family: "+family) }
                            if let prompt=pending.prompt { Text(prompt).textSelection(.enabled) }
                            if let seed=pending.seed { Text("Seed: "+String(seed)) }
                        }
                    }
                    Section("Reviewed identity") {
                        Text("Actor: "+pending.actor.uuidString).textSelection(.enabled)
                        Text("Workspace: "+pending.workspace.uuidString).textSelection(.enabled)
                        Text("Objective: "+pending.root.uuidString).textSelection(.enabled)
                        Text("Graph digest: "+pending.digest).textSelection(.enabled)
                    }
                    Button(pending.isCancellation ? "Confirm cancellation" : pending.operation=="authorize_nodes" ? "Confirm authorization" : "Confirm revocation",
                           role:pending.operation=="authorize_nodes" ? nil : .destructive) {
                        pendingGraphAction=nil
                        Task { await changeGraphNode(pending) }
                    }.disabled(busy)
                    Button("Keep current state",role:.cancel) { pendingGraphAction=nil }
                }.navigationTitle("Review graph operation")
            }
        }
        .onChange(of:workspace) { _ in
            invalidateReview()
            objective="";source="";ceiling="";preference="local"
            joinReleased=false;graphOutline=false;output=256;seconds=300;delay=0
        }
        .onDisappear { invalidateReview() }
    }

    @MainActor private func invalidateReview() {
        requestEpoch=UUID();busy=false;report=nil;reviewedBody=nil;notice="";stopping=nil
        pendingGraphAction=nil;graphCancellationReceipt=nil
        graphGrantReceipt=nil;inferenceConsents=[];transferConsents=[];mediaConsent=false
        selectedMediaRoute="";selectedMediaSource="";selectedCaptionSource=""
    }

    @MainActor private func changeGraphNode(_ pending: PendingGraphAction) async {
        guard !busy, pending.workspace==workspace, let snapshot=report,
              snapshot.workspace_id==pending.workspace, snapshot.actor_id==pending.actor,
              snapshot.id==pending.root, snapshot.graph_digest==pending.digest, snapshot.state=="bound",
              let node=snapshot.nodes?.first(where:{$0.id==pending.node}),
              node.action==pending.action,
              node.objective==pending.objective, node.tool==pending.tool, node.input==pending.input,
              node.family==pending.family,node.prompt==pending.prompt,node.seed==pending.seed,node.after==pending.after,
              ["authorize_nodes","revoke_node_authorization","cancel_node","cancel_branch"].contains(pending.operation) else {
            notice="The reviewed graph changed. Refresh it before changing this node."
            return
        }
        if pending.operation=="authorize_nodes" &&
           (!(node.action=="tool" || node.action=="knowledge") || node.tool==nil || node.input==nil ||
            node.job_id != nil || node.auto_authorized==true || node.cancellation_requested==true || node.state=="cancelled") {
            notice="This node is no longer eligible for fixed-input authorization. Refresh its state."
            return
        }
        if pending.operation=="revoke_node_authorization" && (node.grant_revocable ?? node.auto_authorized) != true {
            notice="The automatic authorization changed. Refresh its state before revoking."
            return
        }
        let epoch=requestEpoch
        busy=true;report=nil;reviewedBody=nil;stopping=nil;graphCancellationReceipt=nil
        graphGrantReceipt=nil;inferenceConsents=[];transferConsents=[];mediaConsent=false
        notice=pending.isCancellation ? "Requesting graph cancellation…" : "Updating graph authorization…"
        defer { if requestEpoch==epoch { busy=false } }
        do {
            guard try await api.approvalIdentity()==pending.actor else { throw APIError.denied }
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            var body:[String:Any]=[
                "operation":pending.operation,"id":pending.root.uuidString.lowercased(),
                "graph_root":pending.root.uuidString.lowercased(),"graph_digest":pending.digest,"consent":true]
            if pending.operation=="authorize_nodes" { body["graph_nodes"]=[pending.node] }
            else { body["graph_node"]=pending.node }
            let data=try await api.templateCommand(pending.workspace,pending.actor,"routes",body)
            let result=try JSONDecoder().decode(RouteReport.self,from:data)
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            guard result.workspace_id==pending.workspace,result.actor_id==pending.actor,
                  result.id==pending.root,result.graph_digest==pending.digest,
                  result.operation==pending.operation,
                  pending.operation=="authorize_nodes" ? result.graph_nodes==[pending.node] : result.graph_node==pending.node,
                  try await api.approvalIdentity()==pending.actor else { throw APIError.invalidResponse }
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            if pending.isCancellation {
                let known=snapshot.nodes ?? [], finalNodeId=snapshot.final_node_id ?? known.last?.id ?? "finish"
                guard let selected=result.cancelled_nodes,!selected.isEmpty,selected.count<=15,
                      Set(selected).count==selected.count,selected.contains(pending.node),
                      selected.allSatisfy({id in known.contains(where:{$0.id==id})}),
                      pending.operation != "cancel_node" || selected==[pending.node],
                      pending.node==finalNodeId || !selected.contains(finalNodeId),
                      let receipts=result.cancellations,Set(receipts.map(\.job_id)).count==receipts.count,
                      receipts.allSatisfy({receipt in
                          guard let job=UUID(uuidString:receipt.job_id) else { return false }
                          return selected.contains(receipt.node) && known.contains(where:{
                              $0.id==receipt.node && ($0.job_id==nil || $0.job_id==job)
                          })
                      }) else {
                    throw APIError.invalidResponse
                }
                graphCancellationReceipt=result;report=result
                let refreshedData=try await api.templateCommand(pending.workspace,pending.actor,"routes",[
                    "operation":"graph","id":pending.root.uuidString.lowercased()])
                let refreshed=try JSONDecoder().decode(RouteReport.self,from:refreshedData)
                guard requestEpoch==epoch,!Task.isCancelled else { return }
                guard refreshed.id==pending.root,refreshed.workspace_id==pending.workspace,refreshed.actor_id==pending.actor,
                      refreshed.graph_digest==pending.digest,refreshed.state=="bound",refreshed.nodes != nil,
                      try await api.approvalIdentity()==pending.actor else { throw APIError.invalidResponse }
                guard requestEpoch==epoch,!Task.isCancelled else { return }
                report=refreshed
                notice="Cancellation recorded for the selected nodes. Graph state refreshed from the server."
            } else {
                guard result.state=="bound",result.nodes?.contains(where:{$0.id==pending.node})==true else { throw APIError.invalidResponse }
                report=result
                notice="Graph authorization state refreshed from the server."
            }
        } catch {
            let currentActor=try? await api.approvalIdentity()
            if requestEpoch==epoch {
                guard currentActor==pending.actor else {
                    report=nil;graphCancellationReceipt=nil
                    notice="The session changed. Reopen the graph with the current account before another action."
                    return
                }
                notice=graphCancellationReceipt == nil
                    ? "Operation outcome is not confirmed. Refresh history and reopen the graph before another action."
                    : "Cancellation was recorded, but the current graph could not be refreshed. Review the receipt and refresh the graph."
            }
        }
    }

    @MainActor private func send(_ operation: String, _ digest: String? = nil, root: UUID? = nil,
        graphRoot: UUID? = nil, node: String? = nil, planDigest: String? = nil,
        requestID: UUID? = nil, mediaRoute: RouteReport.MediaRoute? = nil,
        mediaSource: String? = nil, mediaCaptionSource: String? = nil) async {
        guard !busy else { return }
        let epoch=requestEpoch
        let requestWorkspace=workspace
        busy = true
        stopping = nil
        defer { if requestEpoch==epoch { busy = false } }
        let previous = report
        let savedReview=reviewedBody
        let savedChannel=reviewedChannel
        let approvedInference=inferenceConsents,approvedTransfer=transferConsents,approvedMedia=mediaConsent
        reviewedBody=nil
        graphCancellationReceipt=nil
        graphGrantReceipt=nil;inferenceConsents=[];transferConsents=[];mediaConsent=false
        report = nil
        do {
            let actor = try await api.approvalIdentity()
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            let id = root ?? requestID ?? (digest == nil ? UUID() : previous?.id)
            guard let id, (root == nil && digest == nil && graphRoot == nil) ||
                  (previous?.actor_id == actor && previous?.workspace_id == requestWorkspace) else { throw APIError.denied }
            if let graphRoot,let node,let planDigest {
                guard previous?.graph_digest==planDigest,
                      (previous?.id==graphRoot && previous?.nodes?.contains(where:{$0.id==node})==true) ||
                      (previous?.graph_root==graphRoot && previous?.graph_node==node) else { throw APIError.denied }
            }
            var body: [String:Any] = ["operation":operation,"id":id.uuidString.lowercased(),
               "objective":objective,"preference":preference == "hosted" ? "gemini" : preference,
               "seconds":seconds,"delay":delay,"max_output":output,"graph_outline":graphOutline]
            if !source.isEmpty && operation != "history" && root == nil {
                body["source_id"] = source
                body["join_released"] = preference=="local" && joinReleased
            }
            if !ceiling.isEmpty && root == nil {
                guard let parsed = Int(ceiling) else { throw APIError.invalidResponse }
                body["aggregate_total_limit"] = parsed
            }
            var channel = preference == "hosted" && source.isEmpty ? "hostedRoutes" : (preference == "local" && source.isEmpty ? "localRoutes" : "routes")
            var grantKind:String?,grantProvider:String?
            if operation=="history" { body=["operation":"history","id":id.uuidString.lowercased()] }
            if let root {
                body=["operation":operation,"id":root.uuidString.lowercased(),"consent":operation=="stop" || operation=="bind_graph"]
                if let planDigest { body["graph_digest"]=planDigest }
                channel="routes"
            } else if let graphRoot,let node,let planDigest {
                body=["operation":"preview","id":id.uuidString.lowercased(),
                    "graph_root":graphRoot.uuidString.lowercased(),"graph_node":node,"graph_digest":planDigest]
                let target=previous?.node ?? previous?.nodes?.first(where:{$0.id==node})
                if target?.action=="media",target?.prompt=="captions-stream" {
                    guard (60...3060).contains(mediaCompletionSeconds) else{throw APIError.configuration}
                    body["media_completion_seconds"]=mediaCompletionSeconds
                }
                if let mediaRoute {
                    let encoded=try JSONEncoder().encode(mediaRoute)
                    body["media_route"]=try JSONSerialization.jsonObject(with:encoded)
                }
                if let mediaSource { body["media_source_token"]=mediaSource }
                if let mediaCaptionSource { body["media_caption_source_token"]=mediaCaptionSource }
                channel="routes"
            }
            if let digest {
                guard var saved=savedReview,saved["id"] as? String==id.uuidString.lowercased(),
                      previous?.decision==digest || previous?.routes?.contains(where:{$0.decision==digest})==true else { throw APIError.denied }
                guard operation=="submit",saved["operation"] as? String=="preview" else { throw APIError.denied }
                if let root=saved["graph_root"] as? String {
                    guard previous?.graph_root?.uuidString.lowercased()==root,
                          previous?.graph_node==saved["graph_node"] as? String,
                          previous?.graph_digest==saved["graph_digest"] as? String else { throw APIError.denied }
                }
                if let candidate=previous?.routes?.first(where:{$0.decision==digest}),["local","gemini"].contains(candidate.provider) {
                    guard approvedInference.contains(digest),candidate.provider != "gemini" || approvedTransfer.contains(digest) else { throw APIError.denied }
                    if saved["graph_root"] != nil {
                        guard let review=candidate.model_review,
                              review["workspace_id"]?.stringValue==requestWorkspace.uuidString.lowercased(),
                              review["actor_id"]?.stringValue==actor.uuidString.lowercased(),
                              review["request_id"]?.stringValue==id.uuidString.lowercased(),
                              review["root_id"]?.stringValue==saved["graph_root"] as? String,
                              review["node"]?.stringValue==saved["graph_node"] as? String,
                              review["graph_digest"]?.stringValue==saved["graph_digest"] as? String,
                              review["selection"]?["action"]?.stringValue==candidate.provider,
                              review["selection"]?["prompt"]?.stringValue==candidate.prompt else { throw APIError.denied }
                        grantKind="model";grantProvider=candidate.provider
                        if candidate.provider=="gemini" { saved["context_transfer_consent"]=true }
                    }
                } else if previous?.operation_kind=="media" {
                    guard approvedMedia,saved["graph_root"] != nil else { throw APIError.denied }
                    grantKind="media";grantProvider="local_media"
                }
                saved["operation"]="submit";saved["decision"]=digest;saved["consent"]=true
                body=saved;channel=savedChannel
            }
            let data = try await api.templateCommand(requestWorkspace, actor, channel, body)
            let result = try JSONDecoder().decode(RouteReport.self, from:data)
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            guard result.id == id, result.actor_id == actor, result.workspace_id == requestWorkspace,
                  digest == nil || result.decision == digest,
                  try await api.approvalIdentity()==actor else {
                throw APIError.invalidResponse
            }
            guard requestEpoch==epoch,!Task.isCancelled else { return }
            if let graphRoot,let node,let planDigest {
                guard result.graph_digest==planDigest,result.graph_node==node,result.graph_root==graphRoot else {
                    throw APIError.invalidResponse
                }
            }
            if operation=="bind_graph",result.graph_digest != planDigest { throw APIError.invalidResponse }
            if operation=="stop" {notice="Stop requested. Sent requests still require settlement."}
            else if let digest,let grantKind,let grantProvider {
                let receipt=try JSONDecoder().decode(GraphGrantReceipt.self,from:data)
                let graph=receipt.graph
                guard receipt.id==id,receipt.workspace_id==requestWorkspace,receipt.actor_id==actor,
                      receipt.graph_root.uuidString.lowercased()==body["graph_root"] as? String,
                      receipt.graph_node==body["graph_node"] as? String,receipt.graph_digest==body["graph_digest"] as? String,
                      receipt.decision==digest,receipt.operation_kind==grantKind,receipt.provider==grantProvider,
                      ["authorized","revoked","expired"].contains(receipt.authorization_state),
                      receipt.grant_digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                      graph.workspace_id==requestWorkspace,graph.actor_id==actor,graph.id==receipt.graph_root,graph.state=="bound",
                      let currentDigest=graph.graph_digest,currentDigest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                      let nodes=graph.nodes,(2...15).contains(nodes.count),Set(nodes.map(\.id)).count==nodes.count,
                      currentDigest != receipt.graph_digest || nodes.contains(where:{$0.id==receipt.graph_node}) else { throw APIError.invalidResponse }
                graphGrantReceipt=receipt;report=graph
                notice="Exact "+grantKind+" authorization confirmed: "+routeStateLabel(receipt.authorization_state)+". Current graph activity is refreshed."
            }
            else if digest == nil {
                if operation=="preview" {reviewedBody=body;reviewedChannel=channel}
                report = result; notice = ""
            }
            else { notice = id.uuidString + " · " + (result.state ?? "") + ". See run history for activity and cancellation." }
        } catch {
            if requestEpoch==epoch { notice = "Route unavailable or changed. Check history before resubmitting." }
        }
    }
}

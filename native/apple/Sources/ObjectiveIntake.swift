import SwiftUI

private struct DeliverablePage: Decodable {
    struct Item: Decodable {
        let workspace_id, actor_id, objective_id, plan_id: UUID
        let title, status: String
        let publication_receipt_digest: String?
        let steps_succeeded, steps_total, steps_failed, steps_skipped: Int?
        let objective_version, required_total, required_succeeded: Int?
    }
    let workspace_id, actor_id, objective_id: UUID
    let version: Int
    let at_limit: Bool
    let run_summary: String?
    let items: [Item]

    func summary() throws -> String {
        guard items.count <= 50 else { throw APIError.invalidResponse }
        var lines: [String] = []
        if let run_summary {
            guard (1...128).contains(run_summary.count) else { throw APIError.invalidResponse }
            lines.append(run_summary)
        }
        if at_limit { lines.append("Only the latest 50 records were checked.") }
        if items.isEmpty { lines.append("No recent results to display.") }
        for item in items {
            guard item.workspace_id == workspace_id, item.actor_id == actor_id, item.objective_id == objective_id,
                  ["published", "draft"].contains(item.status) else { throw APIError.invalidResponse }
            var line = item.title + " · " + item.status + " · plan " + item.plan_id.uuidString
            if let revision = item.objective_version {
                guard revision >= 1, revision <= version else { throw APIError.invalidResponse }
                line += " · objective revision \(revision)"
            } else { line += " · objective revision unconfirmed" }
            if item.steps_total != nil || item.steps_succeeded != nil || item.steps_failed != nil ||
                item.steps_skipped != nil || item.required_total != nil || item.required_succeeded != nil {
                guard let total = item.steps_total, (1...50).contains(total), let passed = item.steps_succeeded,
                      (0...total).contains(passed) else { throw APIError.invalidResponse }
                line += " · \(passed) of \(total) linked steps succeeded"
                if item.required_total != nil || item.required_succeeded != nil {
                    guard item.objective_version != nil, let required = item.required_total, let met = item.required_succeeded,
                          (1...total).contains(required), (0...min(required, passed)).contains(met),
                          required - met <= total - passed else { throw APIError.invalidResponse }
                    line += " · \(met) of \(required) required steps succeeded"
                }
                if item.steps_failed != nil || item.steps_skipped != nil {
                    guard let failed = item.steps_failed, let skipped = item.steps_skipped,
                          (0...total).contains(failed), (0...total).contains(skipped),
                          passed + failed + skipped == total else { throw APIError.invalidResponse }
                    line += " · \(failed) failed · \(skipped) skipped"
                }
            }
            if item.status == "published" {
                guard let receipt = item.publication_receipt_digest, receipt.utf8.count == 64,
                      receipt.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                    throw APIError.invalidResponse
                }
                line += " · receipt " + receipt
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

private struct ModelHandoff: Decodable {
    struct Attempt: Decodable {
        let attempt: Int
        let expired: Bool
        let published: String?
    }
    let run_id: UUID
    let context_bound: Bool
    let attempts: [Attempt]

    func summary() throws -> String {
        var limit = 4
        var lines: [String] = []
        for item in attempts {
            guard (1..<limit).contains(item.attempt), item.published?.isEmpty != true else {
                throw APIError.invalidResponse
            }
            limit = item.attempt
            let state = item.published != nil ? "selection published" :
                (item.expired ? "lease expired without confirmation" : "awaiting publication")
            lines.append("Attempt \(item.attempt) · " + state)
        }
        if lines.isEmpty { lines.append("No worker switch recorded.") }
        lines.append(context_bound ? "Listener profile bound." : "No listener profile bound.")
        return lines.joined(separator: "\n")
    }
}

private struct LocalRoutePreview: Decodable {
    let engine, device: String
    let input_tokens, output_reserved, context_limit: Int
    let capacity_reserved: Bool
    let dispatch_allowed, plan_required: Bool?
    let objective_version: Int?
    let route_token, active_model, active_revision, suggested_model, transition_token: String?

    private func validToken(_ token: String?) -> String? {
        guard let token, token.utf8.count == 64,
              token.allSatisfy({ $0.isHexDigit && !$0.isUppercase && $0.isASCII }) else { return nil }
        return token
    }

    var runToken: String? { dispatch_allowed == true && plan_required != true ? validToken(route_token) : nil }
    var switchToken: String? {
        guard dispatch_allowed == true || plan_required == true, suggested_model?.isEmpty == false else { return nil }
        return validToken(transition_token)
    }
}

private struct ModelTransition: Equatable {
    let id: String
    let actor, objective: UUID
    let version: Int
}

private struct TransitionStatus: Decodable {
    enum State: String, Decodable {
        case requested, draining, loading, ready, restored, superseded, failed
    }
    let state: State
}

private struct ObjectiveRelease: Decodable {
    let job_id, objective_id: UUID
    let objective_version, attempt: Int
    let device, release_reason, released_at: String
    let reservation_released: Bool
}

private struct ObjectiveDispatch: Decodable {
    let id: UUID
    let state: String
    var active: Bool { ["queued", "running"].contains(state) }
}

struct SourceReferences: View {
    let lines: [String]?

    var body: some View {
        if let lines, !lines.isEmpty {
            DisclosureGroup("Source references") {
                ForEach(lines.indices, id: \.self) { index in
                    Text(verbatim: lines[index]).textSelection(.enabled)
                }
            }
        }
    }
}

private struct CitationSearch: View {
    let version: Int
    let clear: () -> Void
    let search: ([String: Any]) -> Void
    @State private var query = ""
    @State private var collection = ""
    @State private var method = "text"

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Find document evidence", text: $query)
            TextField("Collection (optional)", text: $collection)
            Picker("Search method", selection: $method) {
                Text("Text").tag("text")
                Text("Vector").tag("vector")
                Text("Hybrid").tag("hybrid")
            }
            Button(method == "text" ? "Find exact citations" : "Embed query locally and find citations") {
                var discovery: [String: Any] = ["version": version, "method": method, "confirmed": true,
                                                "query": query.trimmingCharacters(in: .whitespacesAndNewlines)]
                let name = collection.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { discovery["collection"] = name }
                search(discovery)
            }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                       query.count > 256 || collection.count > 80)
        }
        .onChange(of: query) { _, _ in clear() }
        .onChange(of: collection) { _, _ in clear() }
        .onChange(of: method) { _, _ in clear() }
    }
}

private struct IntakeSnapshot: Decodable {
    struct Intake: Decodable {
        struct Missing: Decodable, Identifiable { let id, question: String }
        let instructions: String
        let missing_inputs: [Missing]
    }
    struct Proposal: Decodable, Identifiable {
        struct Plan: Decodable {
            struct Task: Decodable, Identifiable { let id: String; let after, deliverables: [String] }
            struct Requirement: Decodable, Identifiable { let id, outcome, completion: String }
            struct Route: Decodable { let model, reason: String; let input_tokens: Int?; let output_ceiling: Int }
            struct Capability: Decodable { let local_text, gemini: String }
            struct Graph: Decodable {
                struct Operation: Decodable, Identifiable {
                    let id, action, objective: String
                    let tool, input, family, prompt: String?
                    let seed: Int?
                }
                let tasks: [Operation]
            }
            struct Sandbox: Decodable { let action: String }
            let deterministic: Sandbox?
            let route_graph: Graph?
            let strategy: String
            let blockers: [String]
            let tasks: [Task]
            let requirements: [Requirement]
            let routes: [Route]
            let capabilities: Capability
        }
        let id: UUID
        let digest, state: String
        let revision, intake_version: Int
        let review_notes: [String]?
        let evidence_summary: String?
        let compaction_action: String?
        let plan: Plan?
    }
    struct ExecutionRoute: Decodable, Identifiable {
        var id: String { decision }
        let decision, model, processor: String
        let transfer: String?
        let input_tokens, output_ceiling: Int
    }
    struct Job: Decodable {
        let id: UUID
        let state: String
        let cancellation_requested, graph_open: Bool?
        let graph_revision, graph_active: Int?
    }
    let proposal_id: UUID?
    let digest, prompt: String?
    let seconds: Int?
    let routes: [ExecutionRoute]?
    let job: Job?
    let execution: Job?
    let sandbox_output, sandbox_notice: String?
    let synthesis_output, synthesis_notice: String?
    let citation_review: [String]?
    struct StudioCopy: Decodable {
        let id: UUID
        let title, digest: String
        let bytes: Int
        let saved: Bool
    }
    let studio_copy, reference_copy: StudioCopy?
    let studio_notice, reference_copy_notice: String?
    struct Evaluation: Decodable, Identifiable {
        var id: UUID { proposal_id }
        let proposal_id: UUID
        let intake_version: Int
        let state: String
        let retryable: Bool
    }
    let evaluations: [Evaluation]?
    let id, actor_id, workspace_id: UUID
    let execution_authorized: Bool
    struct EvidenceReview: Decodable {
        struct Source: Decodable { let label, selected: String }
        struct Target: Decodable, Identifiable { let id, label: String }
        let sources: [Source]
        let targets: [Target]
    }
    struct PriorAnswer: Decodable {
        let version: Int
        let answer: String
    }
    struct SavedAnswer: Decodable {
        let version: Int
        let question, answer: String
        let active: Bool
    }
    let answer_history: [SavedAnswer]?
    let answer_history_notice: String?
    let previous_answers: [String: PriorAnswer]?
    let evidence_review: EvidenceReview?
    let reference_choices: [[String: String]]?
    struct ReleaseNote: Decodable, Identifiable {
        let key, digest, outcome, anchor, answer: String
        let selected, editable: Bool?
        let replay_id: String?
        let choice_version: Int?
        var id: String { key }
    }
    struct ToolReview: Decodable {
        struct Permission: Decodable {
            let label, name: String
            let impact, digest: String?
            let active: Bool
        }
        struct Activity: Decodable {
            let plan, summary, usage, timing: String
            let steps, events: [String]
            let impact, performance: [String]?
        }
        struct Output: Decodable, Identifiable {
            let id, plan, title, status, answer, digest: String
            let receipt: String?
            let version: Int
            let publishable: Bool
            let studio_copy: StudioCopy?
            let studio_notice: String?
        }
        let activity: Activity?
        let results: [Output]?
        let summary, capacity: String
        let timeline: [String]?
        let queue_notice: String?
        let dispatch_notice: String?
        let steps: [String]
        let owner: Bool
        let permissions: [Permission]
        let digest, request_id, receipt, blocker: String?
        let request_version: Int?
        struct Report: Decodable {
            let id: String
            let studio_copy: StudioCopy?
            let studio_notice: String?
        }
        struct Remaining: Decodable {
            let report: Report?
            let draft: UUID?
            let overview, notice: String?
            let plan, digest: String
            let steps: [String]?
        }
        struct Original: Decodable {
            let id: UUID
            let overview: String
        }
        let original: Original?
        let permission_review: [String]?
        let remaining: Remaining?
        let run_id: UUID?
        let live: Bool?
    }
    var tool_review: ToolReview?
    let release_notes: [ReleaseNote]?
    let release_notice: String?
    let shortlist_options: [[String: String]]?
    struct SummaryRevision: Decodable { let description, contract: String }
    let summary_revision: SummaryRevision?
    let shortlist_notice, shortlist_revision: String?
    let reference_notice: String?
    let can_interpret, can_continue_interpretation: Bool?
    let state: String?
    let version: Int?
    struct Previous: Decodable {
        let previous_version: Int
        let intake: Intake?
    }
    let intake_history: [Previous]?
    let intake: Intake?
    let answers: [String: String]?
    let proposals: [Proposal]?
}

private struct ToolReviewControls: View {
    let review: IntakeSnapshot.ToolReview?
    let version: Int
    let submit: (String, [String: Any]) -> Void
    let openDraft: (UUID) -> Void

    private struct Decision: Identifiable {
        let id = UUID()
        let label, operation: String
        let values: [String: Any]
    }
    @State private var decision: Decision?

    @ViewBuilder
    private func privateCopy(_ artifact: String, _ offer: IntakeSnapshot.StudioCopy?, _ notice: String?) -> some View {
        if let message = notice { Text(verbatim: message) }
        if let copy = offer {
            Text(verbatim: copy.title + " · " + String(copy.bytes) + " bytes")
            if copy.saved {
                Text("Saved privately in Studio under Objectives.")
            } else {
                Button("Save private copy to Studio") {
                    decision = Decision(label: "Keep this private copy in Studio after the result expires",
                        operation: "save_tool_result", values: ["artifact_id": artifact, "digest": copy.digest])
                }
            }
        }
    }

    var body: some View {
        Group {
            Button(review == nil ? "Review sandbox run" : "Refresh sandbox run") {
                submit("review_tools", ["version": version])
            }
            if let review {
                if let receipt = review.receipt { Text(verbatim: receipt) }
                Text(verbatim: review.summary)
                if let notice = review.queue_notice { Text(verbatim: notice) }
                if let notice = review.dispatch_notice { Text(verbatim: notice) }
                if let activity = review.activity {
                    Text(verbatim: activity.summary)
                    if let impact = activity.impact, !impact.isEmpty {
                        Text("Dependency impact").font(.headline)
                        ForEach(impact, id: \.self) { Text(verbatim: $0) }
                    }
                    DisclosureGroup("Assignments and resource use") {
                        Text(verbatim: "Plan " + activity.plan)
                        Text(verbatim: activity.timing)
                        Text(verbatim: activity.usage)
                        if let performance = activity.performance, !performance.isEmpty {
                            Text("Time and agent usage").font(.headline)
                            ForEach(performance, id: \.self) { Text(verbatim: $0) }
                        }
                        ForEach(activity.steps, id: \.self) { Text(verbatim: $0) }
                        Text("Queue history").font(.headline)
                        ForEach(activity.events.indices, id: \.self) { Text(verbatim: activity.events[$0]) }
                    }
                }
                ForEach(review.results ?? []) { item in
                    VStack(alignment: .leading) {
                        Text(verbatim: item.title + " · " + item.status).font(.headline)
                        Text(verbatim: item.answer).textSelection(.enabled)
                        privateCopy(item.id, item.studio_copy, item.studio_notice)
                        if let receipt = item.receipt {
                            Text(verbatim: "Publication receipt " + receipt).font(.footnote).textSelection(.enabled)
                        } else if item.publishable {
                            Button("Publish this result") {
                                decision = Decision(label: "Publish this result in the workspace for revision " + String(version),
                                    operation: "publish_tool_result", values: ["plan_id": item.plan,
                                        "artifact_id": item.id, "artifact_version": item.version, "digest": item.digest])
                            }
                        }
                    }
                }
                ForEach(review.timeline ?? [], id: \.self) { event in
                    Text(verbatim: event).font(.footnote)
                }
                Text(verbatim: review.capacity)
                if let blocker = review.blocker { Text(verbatim: blocker) }
                if let notes = review.permission_review {
                    Text("Permissions by step").font(.headline)
                    ForEach(notes, id: \.self) { note in Text(verbatim: note) }
                } else {
                    Text("Unavailable optional work and dependent steps may be skipped.")
                }
                ForEach(review.steps, id: \.self) { step in
                    Text(verbatim: step).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
                ForEach(review.permissions, id: \.name) { permission in
                    Text(verbatim: permission.label)
                    if let impact = permission.impact { Text(verbatim: impact) }
                    if review.owner, let digest = permission.digest {
                        let label = (permission.active ? "Revoke " : "Allow for one hour · ") + permission.name + " across this workspace"
                        Button(label) {
                            decision = Decision(label: label, operation: "tool_permission",
                                values: ["capability": permission.name, "enabled": !permission.active, "digest": digest])
                        }
                    }
                }
                if let original = review.original {
                    Text(verbatim: "Original objective " + original.id.uuidString).textSelection(.enabled)
                    Text(verbatim: original.overview).textSelection(.enabled)
                    Button("Open original objective") { openDraft(original.id) }
                }
                if let offer = review.remaining {
                    if let target = offer.draft {
                        Text(verbatim: "Recovery draft " + target.uuidString).textSelection(.enabled)
                        if let overview = offer.overview {
                            Text(verbatim: overview).textSelection(.enabled)
                            if let report = offer.report {
                                privateCopy(report.id, report.studio_copy, report.studio_notice)
                            }
                        }
                        Button("Open recovery draft") { openDraft(target) }
                    } else if let steps = offer.steps {
                        DisclosureGroup("Review unsent work") {
                            if let notice = offer.notice { Text(verbatim: notice) }
                            ForEach(steps, id: \.self) { Text(verbatim: $0) }
                            Button("Save recovery draft") {
                                decision = Decision(label: "Save these steps separately without running them",
                                    operation: "save_remaining", values: ["plan_id": offer.plan, "digest": offer.digest])
                            }
                        }
                    }
                }
                if let digest = review.digest {
                    Button("Queue tool run") {
                        decision = Decision(label: "Authorize one run of the displayed operations for revision " + String(version),
                                            operation: "queue_tools", values: ["digest": digest])
                    }
                }
                if let request = review.request_id, let revision = review.request_version {
                    Button("Cancel tool run", role: .destructive) {
                        decision = Decision(label: "Stop the tool run for revision " + String(revision),
                            operation: "stop_tools", values: ["request_id": request, "request_version": revision])
                    }
                }
            }
        }
        .alert(item: $decision) { action in
            Alert(title: Text(action.label + "?"), primaryButton: .default(Text("Confirm")) {
                var values = action.values
                values["version"] = version
                values["confirmed"] = true
                submit(action.operation, values)
            }, secondaryButton: .cancel())
        }
    }
}

private struct LocalTextDraft: View {
    let save: ([String: Any]) -> Void
    @State private var task = "summary"
    @State private var original = ""
    @State private var revised = ""

    var body: some View {
        let diff = ["line_diff", "revision_report", "revision_report_sha256", "revision_report_optional_sha256"].contains(task)
        let first = original.replacingOccurrences(of: "\r\n", with: "\n")
        let second = revised.replacingOccurrences(of: "\r\n", with: "\n")
        let separator = "\n--- revised ---\n"
        let ambiguous = diff && (first + separator + second).components(separatedBy: separator) != [first, second]
        let remaining = (diff ? 495 - second.unicodeScalars.count : 512) - first.unicodeScalars.count
        DisclosureGroup("Local text tools") {
            Picker("Task", selection: $task) {
                Text("Counts and SHA-256").tag("summary")
                Text("Counts with optional SHA-256").tag("summary_optional_sha256")
                Text("Counts").tag("text_stats")
                Text("SHA-256").tag("sha256")
                Text("Compare lines").tag("line_diff")
                Text("Revision report (counts and line changes)").tag("revision_report")
                Text("Revision report with SHA-256 for both versions").tag("revision_report_sha256")
                Text("Revision report with optional SHA-256").tag("revision_report_optional_sha256")
            }
            TextField("Original text", text: $original, axis: .vertical)
            if diff { TextField("Revised text", text: $revised, axis: .vertical) }
            Text("\(remaining) characters left. Line endings use LF. Saving does not run tools.")
            if ambiguous { Text("Remove the reserved --- revised --- separator from the text before comparing.") }
            Button("Save local text task") {
                var values: [String: Any] = ["original": first, "task": task]
                if diff { values["revised"] = second }
                save(values)
            }.disabled(ambiguous || remaining < 0 || original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                       (diff && revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }.autocorrectionDisabled()
    }
}

private struct EvidenceAssignments: View {
    let review: IntakeSnapshot.EvidenceReview
    let save: ([String]) -> Void
    @State private var edits: [Int: String] = [:]

    var body: some View {
        let values = review.sources.indices.map { edits[$0] ?? review.sources[$0].selected }
        VStack(alignment: .leading) {
            Text("Assign each original source to a required local output. Other steps can use released results. Saving creates a revision without running it. Review any prior clarification answers again.")
            ForEach(review.sources.indices, id: \.self) { index in
                Text(verbatim: review.sources[index].label)
                Picker("Local output", selection: Binding(get: { values[index] }, set: { edits[index] = $0 })) {
                    Text("Choose a required output").tag("")
                    ForEach(review.targets) { target in Text(verbatim: target.label).tag(target.id) }
                }
            }
            Button("Save evidence assignments") { save(values) }
                .disabled(values.contains("") || values == review.sources.map(\.selected))
        }
    }
}

private struct RecentObjectiveIndex: Decodable {
    struct Entry: Decodable, Identifiable {
        let id: UUID
        let created_at: String
        let version: Int
        let cancelled: Bool
    }
    let actor_id, workspace_id, id: UUID
    let execution_authorized: Bool
    let items: [Entry]
}

struct ObjectiveIntake: View {
    @State private var recent: [RecentObjectiveIndex.Entry] = []
    let api: NativeAPI
    let workspace: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var sandboxPaused = false
    @State private var sandboxStale = false
    @State private var citations: [[String: String]] = []
    @State private var retainedContract = ""
    @State private var revisionText = ""
    @State private var instructions = ""
    @State private var missing = ""
    @State private var id = ""
    @State private var view: IntakeSnapshot?
    @State private var proposals: [IntakeSnapshot.Proposal] = []
    @State private var evaluations: [IntakeSnapshot.Evaluation] = []
    @State private var answers: [String: String] = [:]
    @State private var localPreview: LocalRoutePreview?
    @State private var switchReview: String?
    @State private var transition: ModelTransition?
    @State private var cancellationReview: ModelTransition?
    @State private var transitionMessage = ""
    @State private var dispatch: ObjectiveDispatch?
    @State private var dispatchActor: UUID?
    @State private var localAnswer: String?
    @State private var notice = ""
    @State private var pending: Task<Void, Never>?
    @State private var confirmation: String?
    @State private var selected: IntakeSnapshot.Proposal?
    @State private var launch: IntakeSnapshot?
    @State private var selectedRoute: IntakeSnapshot.ExecutionRoute?
    @State private var hosted = false
    @State private var transferDecision: String?
    @State private var generation = UUID()

    private func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ") }

    var body: some View {
        DisclosureGroup("Plan an objective") {
            if id.isEmpty {
                LocalTextDraft { fields in
                    id = UUID().uuidString.lowercased()
                    send("save_tool_draft", fields)
                }
            }
            Toggle("Consider strict-free Gemini for separate review", isOn: $hosted)
            TextField("Objective instructions", text: $instructions, axis: .vertical)
            TextField("Missing information to request, if known", text: $missing)
            Button("Save objective") {
                id = UUID().uuidString.lowercased()
                let question = missing.trimmingCharacters(in: .whitespacesAndNewlines)
                let inputs = question.isEmpty ? [] : [["id": "details", "question": question]]
                send("submit", ["intake": ["instructions": instructions, "surface": "chat", "privacy": hosted ? "review_hosted" : "local_only", "missing_inputs": inputs]])
            }.disabled(!id.isEmpty || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || missing.count > 400)
            TextField("Saved objective ID", text: $id)
                .onChange(of: id) { _, _ in resetDispatch(); citations = []; notice = ""; view = nil; proposals = []; evaluations = []; answers = [:]; launch = nil }
            Button("Check worker availability") { checkWorkers() }
            Button("Browse my retained objectives") { browseRecent() }
            ForEach(recent) { entry in
                Button {
                    recent = []
                    id = entry.id.uuidString.lowercased()
                    send("read")
                } label: {
                    VStack(alignment: .leading) {
                        Text((entry.cancelled ? "Cancelled · " : "") + entry.created_at)
                        Text("Revision " + String(entry.version) + " · " + entry.id.uuidString).font(.caption)
                    }
                }
            }
            if recent.count==32, let last=recent.last {
                Button("Browse older objectives") { browseRecent(before:last.id) }
            }
            Button("Read objective and history") { send("read") }.disabled(UUID(uuidString: id) == nil)
            if !notice.isEmpty { Text(verbatim: notice).textSelection(.enabled) }
            if let view, view.workspace_id == workspace, view.id == UUID(uuidString: id), let version = view.version {
                dispatchControls(view, version: version)
                    .accessibilityHint("Checks the saved objective without running it or reserving capacity.")
                Text(label(view.state ?? "unavailable") + " · revision " + String(version))
                if view.state == "ready_for_planning" || view.state == "clarification_required" {
                    if let run = view.tool_review?.run_id, view.tool_review?.live == true {
                        Button(sandboxPaused ? "Resume sandbox updates" : "Pause sandbox updates") {
                            sandboxPaused.toggle()
                            sandboxStale = false
                        }
                        .task(id: sandboxPaused || pending != nil || scenePhase != .active) {
                            if !sandboxPaused && pending == nil && scenePhase == .active {
                                await followSandbox(view, version: version, run: run)
                            }
                        }
                        .id(run)
                        if sandboxStale { Text("Last known state shown. Resume to reconnect.") }
                    }
                    ToolReviewControls(review: view.tool_review, version: version, submit: send) { target in
                        id = target.uuidString.lowercased()
                        send("read")
                    }
                        .id(view.id.uuidString + String(version))
                        .disabled(revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                }
                if let notice = view.release_notice { Text(notice) }
                if let notes = view.release_notes, !notes.isEmpty {
                    Text("Save a note for review. You can attach it to an eligible local task before approving the exact prompt. Neither action starts work.")
                    ForEach(notes) { note in
                        if note.answer.isEmpty {
                            TextField(note.outcome, text: Binding(get: { answers[note.key] ?? "" },
                                set: { answers[note.key] = $0 }))
                            Text("\(answers[note.key]?.utf8.count ?? 0)/400 UTF-8 bytes")
                            Button("Save review note") {
                                send("clarify_released", ["request_id": UUID().uuidString.lowercased(), "version": version,
                                    "anchor": note.anchor, "released_digest": note.digest,
                                    "answers": [note.key: answers[note.key] ?? ""]])
                            }.disabled((answers[note.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                       (answers[note.key]?.utf8.count ?? 0) > 400)
                        } else {
                            Text(verbatim: note.outcome + " · " + note.answer)
                            if note.selected == true { Text("Attached to the local prompt for " + note.anchor + ".") }
                            if note.editable == true, let replay = note.replay_id,
                               let revision = note.choice_version, let attached = note.selected {
                                Button(attached ? "Remove from local prompt" : "Attach to local prompt") {
                                    send("choose_release_note", ["request_id": UUID().uuidString.lowercased(),
                                        "version": version, "replay_id": replay, "anchor": note.anchor,
                                        "released_digest": note.digest, "choice_version": revision,
                                        "selected": !attached, "confirmed": true])
                                }.disabled(pending != nil)
                            }
                        }
                    }
                }
                if let job = view.execution {
                    Text("Objective job " + job.id.uuidString + " · " + label(job.state) +
                         (job.cancellation_requested == true ? " · cancellation requested" : "")).textSelection(.enabled)
                }
                if view.execution?.state == "succeeded" {
                    if let message = view.synthesis_notice {
                        Text(verbatim: message).font(.headline)
                        if let answer = view.synthesis_output {
                            Text(verbatim: answer).textSelection(.enabled)
                            SourceReferences(lines: view.citation_review)
                        }
                    }
                    if let output = view.sandbox_output {
                        Text("Sandbox result").font(.headline)
                        Text(verbatim: output).font(.body.monospaced()).textSelection(.enabled)
                    } else if let message = view.sandbox_notice {
                        Text(verbatim: message)
                    }
                    if let message = view.studio_notice { Text(verbatim: message) }
                    if let message = view.reference_copy_notice { Text(verbatim: message) }
                    ForEach([view.studio_copy, view.reference_copy].compactMap { $0 }, id: \.id) { copy in
                        let referenced = copy.id == view.reference_copy?.id
                        Text(verbatim: copy.title + " · " + String(copy.bytes) + " bytes")
                        if copy.saved {
                            Text("Saved privately in Studio under Objectives.")
                        } else {
                            Text("The private copy stays in Studio after this result expires.")
                            Button(referenced ? "Save private copy with source references" : "Save private copy to Studio") {
                                send(referenced ? "save_referenced_answer" : "save_answer", ["version": version, "digest": copy.digest,
                                     "actor_id": view.actor_id.uuidString.lowercased(), "confirmed": true])
                            }.disabled(pending != nil)
                        }
                    }
                }
                if let graph = view.execution?.graph_revision {
                    Text("Graph revision " + String(graph) + " · active jobs " +
                         (view.execution?.graph_active.map { String($0) } ?? "unknown") +
                         (view.execution?.graph_open == true ? " · open" : " · closed"))
                }
                if let message = view.answer_history_notice { Text(message) }
                if let answers = view.answer_history, !answers.isEmpty {
                    DisclosureGroup("Saved clarification answers") {
                        ForEach(answers.indices, id: \.self) { index in
                            let item = answers[index]
                            Text("Revision " + String(item.version) + (item.active ? " · In use" : " · Earlier answer"))
                            Text(item.question)
                            Text(item.answer).textSelection(.enabled)
                        }
                    }
                }
                ForEach(view.intake_history ?? [], id: \.previous_version) { prior in
                    Text("Earlier revision " + String(prior.previous_version) + " · " + (prior.intake?.instructions ?? "Unavailable"))
                }
                if let intake = view.intake {
                    if ["ready_for_planning", "clarification_required"].contains(view.state ?? "") {
                        if let review = view.evidence_review {
                            EvidenceAssignments(review: review) { targets in
                                guard let draft = try? JSONSerialization.jsonObject(with: Data(retainedContract.utf8)) as? [String: Any]
                                else { notice = "Reload this objective before revising."; return }
                                send("revise", ["intake": draft, "version": version, "source_assignments": targets,
                                                "request_id": UUID().uuidString.lowercased()])
                            }.id(view.id.uuidString + String(version))
                        }
                        if let notice = view.shortlist_notice { Text(notice) }
                        if let options = view.shortlist_options, !options.isEmpty {
                            DisclosureGroup("Review earlier answers") {
                                Text("Shortlists apply to this version. Attaching creates a revision and requires fresh clarification answers.")
                                ForEach(options, id: \.self) { item in
                                    Button(item["label"] ?? "Review answer") {
                                        guard let turn = item["turn"], let anchor = item["anchor"],
                                              let digest = item["digest"] else { return }
                                        var fields: [String: Any] = ["request_id": UUID().uuidString.lowercased(),
                                            "version": version, "anchor_turn_id": anchor, "candidate_turn_id": turn]
                                        if let selection = item["selection"] {
                                            fields["candidate_id"] = selection
                                            fields["reason"] = "Removed from shortlist"
                                            send("invalidate_candidate", fields)
                                        } else {
                                            fields["candidate_text_digest"] = digest
                                            fields["selection_reason"] = "Shortlisted for review"
                                            send("clarify_candidate", fields)
                                        }
                                    }
                                }
                            }.disabled(revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                        }
                        if let summary = view.summary_revision {
                            Text("Reduce oversized model inputs").font(.headline)
                            Text(verbatim: summary.description)
                            Button("Save revised draft for review") {
                                guard let draft = try? JSONSerialization.jsonObject(with: Data(summary.contract.utf8)) as? [String: Any]
                                else { notice = "Reload this objective before revising."; return }
                                send("revise", ["version": version, "intake": draft, "request_id": UUID().uuidString.lowercased()])
                            }.disabled(pending != nil || revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                        }
                        if let raw = view.shortlist_revision {
                            Button("Attach shortlisted answers as a new revision") {
                                guard let draft = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
                                else { notice = "Reload this objective before revising."; return }
                                send("revise", ["version": version, "intake": draft, "request_id": UUID().uuidString.lowercased()])
                            }.disabled(revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                        }
                        if let notice = view.reference_notice { Text(notice) }
                        CitationSearch(version: version, clear: { citations = [] }) { discovery in
                            send("source_options", ["discovery": discovery])
                        }.id(version)
                        .disabled(revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                        ForEach(citations + (view.reference_choices ?? []), id: \.self) { choice in
                            Button(choice["label"] ?? "Review evidence") {
                                guard var draft = try? JSONSerialization.jsonObject(with: Data(retainedContract.utf8)) as? [String: Any],
                                      let reference = choice["reference"],
                                      let item = try? JSONSerialization.jsonObject(with: Data(reference.utf8)) as? [String: Any]
                                else { notice = "Reload this objective before revising."; return }
                                draft["sources"] = (draft["sources"] as? [[String: Any]] ?? []) + [item]
                                send("revise", ["intake": draft, "version": version, "request_id": UUID().uuidString.lowercased()])
                            }.disabled(revisionText != retainedContract || answers.values.contains { !$0.isEmpty })
                        }
                        if view.state == "ready_for_planning", view.can_interpret == true, view.can_continue_interpretation == true {
                            Button("Prepare interpretation and reviewed follow-up") {
                                guard var draft = try? JSONSerialization.jsonObject(with: Data(retainedContract.utf8)) as? [String: Any]
                                else { notice = "Reload this objective before revising."; return }
                                draft["interpretation_only"] = true
                                draft["continue_after_interpretation"] = true
                                send("revise", ["intake": draft, "version": version, "request_id": UUID().uuidString.lowercased()])
                            }
                        }
                        DisclosureGroup("Edit objective contract and sources") {
                            TextEditor(text: $revisionText).frame(minHeight: 160)
                            Button("Save new revision for review") {
                                guard let updated = try? JSONSerialization.jsonObject(with: Data(revisionText.utf8)) as? [String: Any]
                                else { notice = "Invalid objective JSON"; return }
                                send("revise", ["intake": updated, "version": version, "request_id": UUID().uuidString.lowercased()])
                            }
                        }
                    }
                    Text(intake.instructions).textSelection(.enabled)
                    ForEach(intake.missing_inputs) { item in
                        if let answer = view.answers?[item.id] {
                            Text(item.question + " · " + answer)
                        } else if ["source_evidence", "objective_conflict"].contains(item.id) {
                            Text(item.question)
                        } else if view.state == "clarification_required" {
                            TextField(item.question, text: Binding(get: { answers[item.id] ?? "" },
                                set: { answers[item.id] = $0 }))
                            if let prior = view.previous_answers?[item.id] {
                                Button("Review answer from version \(prior.version)") {
                                    answers[item.id] = prior.answer
                                }.disabled(!(answers[item.id] ?? "").isEmpty)
                            }
                            Button("Save clarification") {
                                send("clarify", ["version": version, "request_id": UUID().uuidString.lowercased(),
                                                 "answers": [item.id: answers[item.id] ?? ""]])
                            }.disabled((answers[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                       (answers[item.id]?.count ?? 0) > 400)
                        }
                    }
                }
                if view.state == "ready_for_planning" {
                    Button("Propose plan") {
                        send("propose", ["version": version, "proposal_id": UUID().uuidString.lowercased()])
                    }
                }
                if ["ready_for_planning", "clarification_required"].contains(view.state ?? "") ||
                    (view.state == "admitted" && (view.execution?.graph_open == true || ["queued", "running"].contains(view.execution?.state ?? ""))) {
                    Button("Cancel objective", role: .destructive) { confirmation = "cancel" }
                }
                ForEach(evaluations.filter { $0.state != "completed" }) { evaluation in
                    Text("Planning evaluation · " + label(evaluation.state))
                    if evaluation.retryable && evaluation.intake_version == version && view.state == "ready_for_planning" {
                        Button("Resume planning evaluation") {
                            send("propose", ["proposal_id": evaluation.proposal_id.uuidString.lowercased(),
                                             "version": evaluation.intake_version])
                        }
                    }
                }
                ForEach(proposals) { proposal in
                    DisclosureGroup("Plan " + String(proposal.revision) + " · " + label(proposal.state)) {
                        if let plan = proposal.plan {
                            Text(label(plan.strategy))
                            if proposal.state == "accepted", proposal.intake_version == version,
                               let summary = proposal.evidence_summary {
                                Text(summary).font(.headline)
                            }
                            if let notes = proposal.review_notes {
                                ForEach(notes.indices, id: \.self) { index in Text(notes[index]) }
                            }
                            if let action = proposal.compaction_action, proposal.state == "awaiting_review",
                               view.state == "ready_for_planning", proposal.intake_version == version {
                                Button(action) { selected = proposal; confirmation = "apply_compaction" }
                                    .disabled(revisionText != retainedContract)
                            }
                            ForEach(plan.requirements) { Text($0.outcome + " · " + $0.completion) }
                            ForEach(plan.tasks) { task in
                                Text(task.id + " · " + task.deliverables.joined(separator: ", ") +
                                     (task.after.isEmpty ? "" : " · after " + task.after.joined(separator: ", ")))
                            }
                            ForEach(plan.route_graph?.tasks ?? []) { node in
                                Text(node.action + " · " + node.objective)
                                Text([node.tool, node.input, node.family, node.prompt, node.seed.map { String($0) }].compactMap { $0 }.joined(separator: " · "))
                            }
                            Text("Local text " + label(plan.capabilities.local_text) + " · Gemini " + label(plan.capabilities.gemini))
                            ForEach(plan.routes.indices, id: \.self) { index in
                                let route = plan.routes[index]
                                Text(route.model + " · " + route.reason)
                                Text("Measured input " + (route.input_tokens.map { String($0) } ?? "unavailable") +
                                     " · output ceiling " + String(route.output_ceiling))
                            }
                            ForEach(plan.blockers, id: \.self) { Text(label($0)) }
                        }
                        let current = proposal.intake_version == version && view.state == "ready_for_planning"
                        if current, proposal.state == "accepted", let plan = proposal.plan, plan.blockers.isEmpty {
                            Button("Review exact execution") {
                                send("launch_preview", ["proposal_id": proposal.id.uuidString.lowercased(),
                                     "digest": proposal.digest, "seconds": plan.deterministic != nil ? 300 : (plan.strategy == "direct" ? 60 : 180)])
                            }
                        }
                        if let launch, launch.proposal_id == proposal.id, launch.digest == proposal.digest,
                           proposal.intake_version == version, proposal.state == "accepted",
                           launch.job != nil || (current && proposal.plan?.blockers.isEmpty == true) {
                            if let job = launch.job {
                                Text("Objective job " + job.id.uuidString + " · " + label(job.state)).textSelection(.enabled)
                            } else {
                                Text(launch.prompt ?? "").textSelection(.enabled)
                                if launch.routes?.isEmpty != false { Text("No reviewed route is currently available.") }
                                ForEach(launch.routes ?? []) { route in
                                    Text(route.model + " · " + route.processor + " · " + String(route.input_tokens) + (route.transfer == nil ? " measured input tokens" : " input token upper bound"))
                                    if let transfer = route.transfer {
                                        Text(transfer).textSelection(.enabled)
                                        Toggle("Consent to this exact Gemini transfer", isOn: Binding(
                                            get: { transferDecision == route.decision },
                                            set: { transferDecision = $0 ? route.decision : nil }))
                                    }
                                    Button(route.transfer == nil ? "Authorize local execution" : "Authorize Gemini execution") {
                                        selected = proposal; selectedRoute = route; confirmation = "launch"
                                    }.disabled(route.transfer != nil && transferDecision != route.decision)
                                }
                            }
                        }
                        if proposal.state == "awaiting_review" && current {
                            if proposal.plan?.blockers.isEmpty == true {
                                Button("Accept plan") { selected = proposal; confirmation = "accept" }
                            }
                            Button("Reject plan", role: .destructive) { selected = proposal; confirmation = "reject" }
                        }
                    }
                }
            }
        }
        .disabled(pending != nil)
        .confirmationDialog("Confirm objective action", isPresented: Binding(get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            Button("Confirm") {
                guard let operation = confirmation else { return }
                if operation == "launch", let proposal = selected, let route = selectedRoute, let seconds = launch?.seconds {
                    send(operation, ["proposal_id": proposal.id.uuidString.lowercased(),
                                     "digest": proposal.digest, "decision": route.decision, "seconds": seconds, "confirmed": true,
                                     "transfer_confirmed": route.transfer != nil && transferDecision == route.decision])
                    transferDecision = nil
                } else if operation == "apply_compaction", let proposal = selected {
                    send(operation, ["proposal_id": proposal.id.uuidString.lowercased(),
                                     "request_id": UUID().uuidString.lowercased(), "digest": proposal.digest,
                                     "version": proposal.intake_version, "confirmed": true])
                } else if let proposal = selected, ["accept", "reject"].contains(operation) {
                    send(operation, ["proposal_id": proposal.id.uuidString.lowercased(),
                                     "digest": proposal.digest, "version": proposal.intake_version, "confirmed": true])
                } else if operation == "cancel" {
                    send("cancel")
                }
                confirmation = nil; selected = nil; selectedRoute = nil
            }
        } message: {
            Text(confirmation == "launch" ? "Authorize the exact reviewed request." :
                 confirmation == "apply_compaction" ? "Save a new evidence revision and review clarification answers again." :
                 confirmation == "accept" ? "Execution requires separate authorization." : "This updates the saved objective or proposal.")
        }
        .onChange(of: workspace) { _, _ in
            resetDispatch()
            recent = []
            generation = UUID()
            pending?.cancel()
            pending = nil
            id = ""
            notice = ""
            view = nil
            launch = nil
            proposals = []
            evaluations = []
            answers = [:]
            citations = []
            retainedContract = ""
            revisionText = ""
            confirmation = nil
            selected = nil
            selectedRoute = nil
        }
        .onDisappear { recent = []; cancellationReview = nil; switchReview = nil; localPreview = nil; generation = UUID(); pending?.cancel(); pending = nil }
    }

    @MainActor
    private func followSandbox(_ saved: IntakeSnapshot, version: Int, run: UUID) async {
        let epoch = generation
        func current() -> Bool {
            !Task.isCancelled && !sandboxPaused && pending == nil && generation == epoch &&
                view?.tool_review?.run_id == run && view?.tool_review?.live == true &&
                view?.actor_id == saved.actor_id && view?.version == version && workspace == saved.workspace_id &&
                saved.id == UUID(uuidString: id)
        }
        do {
            while current() {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                guard current() else { return }
                let body: [String: Any] = ["id": saved.id.uuidString.lowercased(), "version": version, "operation": "review_tools"]
                let data = try await api.templateCommand(workspace, saved.actor_id, "objectives", body)
                let update = try JSONDecoder().decode(IntakeSnapshot.self, from: data)
                guard update.id == saved.id, update.workspace_id == workspace, update.actor_id == saved.actor_id,
                      update.version == version, !update.execution_authorized, let review = update.tool_review,
                      review.run_id == run, review.live != nil, try await api.approvalIdentity() == saved.actor_id
                else { throw APIError.invalidResponse }
                guard current() else { return }
                view?.tool_review = review
            }
        } catch {
            if current() { sandboxPaused = true; sandboxStale = true }
        }
    }

    private func resetDispatch() {
        sandboxStale = false
        sandboxPaused = false
        cancellationReview = nil
        transition = nil
        transitionMessage = ""
        switchReview = nil; localPreview = nil
        dispatch = nil
        dispatchActor = nil
        localAnswer = nil
    }

    private func browseRecent(before:UUID?=nil) {
        guard pending == nil else { return }
        let epoch = generation, correlation = UUID()
        recent = []
        notice = "Reading retained objectives…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            do {
                let actor = try await api.approvalIdentity()
                var command = ["operation":"recent","id":correlation.uuidString.lowercased()]
                command["before"]=before?.uuidString.lowercased()
                let data = try await api.templateCommand(workspace,actor,"objectives",command)
                let page = try JSONDecoder().decode(RecentObjectiveIndex.self,from:data)
                guard page.workspace_id == workspace, page.actor_id == actor, page.id == correlation,
                      !page.execution_authorized, page.items.count <= 32,
                      Set(page.items.map { $0.id }).count == page.items.count,
                      page.items.allSatisfy({ $0.version > 0 }),
                      try await api.approvalIdentity() == actor else { throw APIError.invalidResponse }
                if generation == epoch && !Task.isCancelled {
                    recent = page.items
                    notice = recent.isEmpty ? (before == nil ? "No retained objectives in this workspace." : "No older retained objectives.") : ""
                }
            } catch {
                if generation == epoch && !Task.isCancelled { notice = "Recent objectives unavailable." }
            }
        }
    }

    private func checkWorkers() {
        struct Snapshot: Decodable {
            let workspace_id, actor_id: UUID
            let summary: String
        }
        guard pending == nil else { return }
        let epoch = generation
        notice = "Checking worker hosts…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            do {
                let actor = try await api.approvalIdentity()
                let data = try await api.templateCommand(workspace, actor, "workerAvailability", [:])
                let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
                guard snapshot.workspace_id == workspace, snapshot.actor_id == actor,
                      (1...160).contains(snapshot.summary.count),
                      try await api.approvalIdentity() == actor else { throw APIError.invalidResponse }
                if generation == epoch && !Task.isCancelled { notice = snapshot.summary }
            } catch {
                if generation == epoch && !Task.isCancelled { notice = "Worker status unavailable. Try again." }
            }
        }
    }

    @ViewBuilder
    private func dispatchControls(_ saved: IntakeSnapshot, version: Int) -> some View {
        if let current = transition, current.actor == saved.actor_id,
           current.objective == saved.id, current.version == version {
            ProgressView(transitionMessage)
                .task(id: current.id) { await followTransition(current) }
            Button("Cancel pending switch", role: .destructive) { cancellationReview = current }
                .confirmationDialog("Cancel the pending model switch?", isPresented: Binding(
                    get: { cancellationReview == current },
                    set: { if !$0 { cancellationReview = nil } }),
                    titleVisibility: .visible) {
                    Button("Request cancellation", role: .destructive) {
                        cancelTransition(current)
                    }
                } message: {
                    Text("Request the previous model on the shared listener. The server may decline if another request depends on this switch or it has already completed.")
                }
            Button("Stop tracking switch") {
                transition = nil
                notice = "Tracking stopped. The shared switch may still complete. Check model fit again."
            }
        } else {
            Button("Check local model fit") { checkLocalRoute(saved, version: version) }
                .disabled(dispatch?.active == true)
        }
        if let preview = localPreview, preview.objective_version == version, dispatch?.active != true {
            if let active = preview.active_model, let revision = preview.active_revision {
                Text("Loaded model · \(active) · \(revision)")
            }
            if preview.plan_required == true {
                Text("This objective needs a plan. Switching models does not authorize execution.")
            }
            if let target = preview.suggested_model, let transition = preview.switchToken {
                Button("Load recommended model · \(target)") { switchReview = transition }
                    .confirmationDialog("Switch the shared listener to \(target)?", isPresented: Binding(
                        get: { switchReview == transition }, set: { if !$0 { switchReview = nil } }),
                        titleVisibility: .visible) {
                        Button("Confirm switch", role: .destructive) {
                            localOperation(saved, version: version, operation: "prepare", token: transition)
                        }
                    } message: {
                        Text("Queued jobs pinned to the previous model may be interrupted. Running the objective requires separate confirmation.")
                    }
            }
        }
        if let token = localPreview?.runToken, dispatch?.active != true {
            Text("Run this saved objective using the reviewed local model?")
            Button("Confirm and run locally") {
                localOperation(saved, version: version, operation: "dispatch", token: token)
            }
        }
        if saved.state == "ready_for_planning" || saved.state == "clarification_required" {
            Button("Review recent results across plans") {
                localOperation(saved, version: version, operation: "deliverables")
            }
        }
        if let dispatch, dispatchActor == saved.actor_id {
            Text("Local run · " + label(dispatch.state))
            Text(dispatch.id.uuidString).textSelection(.enabled)
            Button("Check model handoff") {
                localOperation(saved, version: version, operation: "history")
            }
            Button("Refresh local result") {
                localOperation(saved, version: version, operation: "read")
            }
            if dispatch.active {
                Button("Cancel local run", role: .destructive) {
                    localOperation(saved, version: version, operation: "cancel")
                }
            }
            if !dispatch.active {
                Button("Check resource release") {
                    localOperation(saved, version: version, operation: "releases")
                }
            }
            if let localAnswer { Text(verbatim: localAnswer).textSelection(.enabled) }
        }
    }

    private func localOperation(_ saved: IntakeSnapshot, version: Int, operation: String, token: String? = nil) {
        guard pending == nil, saved.id == UUID(uuidString: id), saved.workspace_id == workspace,
              view?.actor_id == saved.actor_id, view?.version == version else { return }
        let epoch = generation
        let previous = dispatch
        var values: [String: Any]
        if operation == "dispatch" || operation == "prepare" {
            guard let token, let preview = localPreview, preview.objective_version == version,
                  token == (operation == "prepare" ? preview.switchToken : preview.runToken),
                  previous?.active != true else { return }
            values = ["objective_id": saved.id.uuidString.lowercased(), "objective_version": version,
                      "route_token": token, "confirmed": true]
        } else if operation == "deliverables" {
            values = ["objective_id": saved.id.uuidString.lowercased(), "version": version]
        } else {
            guard let previous, dispatchActor == saved.actor_id else { return }
            values = ["id": previous.id.uuidString.lowercased()]
            if operation != "releases" && operation != "history" { values["operation"] = operation }
        }
        switchReview = nil; localPreview = nil
        notice = "Contacting the local execution service…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            do {
                if operation == "deliverables" {
                    let data = try await api.templateCommand(workspace, saved.actor_id, "deliverables", values)
                    let page = try JSONDecoder().decode(DeliverablePage.self, from: data)
                    guard page.workspace_id == workspace, page.actor_id == saved.actor_id,
                          page.objective_id == saved.id, page.version == version,
                          try await api.approvalIdentity() == saved.actor_id else { throw APIError.invalidResponse }
                    guard generation == epoch, !Task.isCancelled, view?.id == saved.id,
                          view?.actor_id == saved.actor_id, view?.version == version,
                          saved.id == UUID(uuidString: id) else { return }
                    notice = try page.summary()
                    return
                }
                if operation == "prepare" {
                    struct Receipt: Decodable { let state, transition_id: String }
                    let data = try await api.templateCommand(workspace, saved.actor_id, "modelPrepare", values)
                    let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                    guard receipt.state == "requested",
                          receipt.transition_id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                          receipt.transition_id.utf8.count == 64,
                          try await api.approvalIdentity() == saved.actor_id else {
                        throw APIError.invalidResponse
                    }
                    guard generation == epoch, !Task.isCancelled, view?.id == saved.id,
                          view?.version == version, view?.actor_id == saved.actor_id else { return }
                    notice = ""
                    transitionMessage = "Switch requested. Waiting for the supervisor…"
                    transition = ModelTransition(id: receipt.transition_id, actor: saved.actor_id,
                                                 objective: saved.id, version: version)
                    return
                }
                if operation == "history" {
                    let data = try await api.templateCommand(workspace, saved.actor_id, "modelHistory", values)
                    let history = try JSONDecoder().decode(ModelHandoff.self, from: data)
                    guard history.run_id == previous?.id,
                          try await api.approvalIdentity() == saved.actor_id else { throw APIError.invalidResponse }
                    guard !Task.isCancelled, generation == epoch, view?.id == saved.id,
                          view?.actor_id == saved.actor_id, view?.version == version,
                          saved.id == UUID(uuidString: id), dispatch?.id == previous?.id else { return }
                    notice = try history.summary()
                    return
                }
                if operation == "releases" {
                    let data = try await api.templateCommand(workspace, saved.actor_id, "modelReleases", values)
                    let rows = try JSONDecoder().decode([ObjectiveRelease].self, from: data)
                    guard rows.count <= 32, rows.allSatisfy({ row in
                        row.job_id == previous?.id && row.objective_id == saved.id &&
                        row.objective_version == version && (1...5).contains(row.attempt) && row.reservation_released &&
                        ["cpu", "cuda"].contains(row.device) && row.release_reason.count <= 64 &&
                        !row.released_at.isEmpty && row.released_at.count <= 64
                    }), try await api.approvalIdentity() == saved.actor_id else { throw APIError.invalidResponse }
                    try Task.checkCancellation()
                    guard generation == epoch, view?.id == saved.id, view?.version == version,
                          view?.actor_id == saved.actor_id, saved.id == UUID(uuidString: id),
                          dispatch?.id == previous?.id else { return }
                    notice = rows.isEmpty ? "No reservation release recorded yet." : rows.map { row in
                        "Attempt \(row.attempt) · \(row.device.uppercased()) reservation released \(row.released_at) · " +
                        label(row.release_reason)
                    }.joined(separator: "\n") + "\nPhysical memory reclamation is unverified."
                    return
                }
                var data = try await api.templateCommand(workspace, saved.actor_id,
                    operation == "dispatch" ? "modelDispatch" : "agent", values)
                if operation == "cancel" {
                    try Task.checkCancellation()
                    var query = values
                    query["operation"] = "read"
                    data = try await api.templateCommand(workspace, saved.actor_id, "agent", query)
                }
                let receipt = try JSONDecoder().decode(ObjectiveDispatch.self, from: data)
                var answer: String?
                if operation != "dispatch" {
                    let run = try JSONDecoder().decode(LocalRun.self, from: data)
                    try run.validate(workspace: workspace)
                    guard run.id == previous?.id, run.actor_id == saved.actor_id else { throw APIError.invalidResponse }
                    answer = run.result?.text
                }
                guard try await api.approvalIdentity() == saved.actor_id else { throw APIError.denied }
                try Task.checkCancellation()
                guard generation == epoch, view?.id == saved.id, view?.version == version,
                      view?.actor_id == saved.actor_id, saved.id == UUID(uuidString: id) else { return }
                dispatchActor = saved.actor_id
                dispatch = receipt
                localAnswer = answer
                notice = operation == "dispatch" ? "Refresh the local result to check execution." : ""
            } catch {
                if generation == epoch && !Task.isCancelled {
                    if operation == "deliverables" {
                        notice = "Results unavailable. Refresh the saved objective."
                        return
                    }
                    notice = operation == "prepare"
                        ? "Switch outcome unknown. Check local model fit before another action."
                        : "Could not confirm the operation. Check local run history before retrying."
                }
            }
        }
    }

    @MainActor private func cancelTransition(_ current: ModelTransition) {
        guard pending == nil, transition == current, view?.actor_id == current.actor,
              view?.workspace_id == workspace, view?.id == current.objective,
              view?.version == current.version, UUID(uuidString: id) == current.objective else { return }
        let epoch = generation
        // Retire the polling task before submitting the confirmed mutation once.
        transition = nil
        cancellationReview = nil
        notice = "Requesting switch cancellation…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            func inScope() -> Bool {
                !Task.isCancelled && generation == epoch && view?.actor_id == current.actor &&
                view?.workspace_id == workspace && view?.id == current.objective &&
                view?.version == current.version && UUID(uuidString: id) == current.objective
            }
            do {
                struct Receipt: Decodable { let state: String }
                guard inScope() else { return }
                let data = try await api.templateCommand(workspace, current.actor, "modelTransition",
                    ["objective_id": current.objective.uuidString.lowercased(),
                     "transition_id": current.id, "cancel": true])
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                guard try await api.approvalIdentity() == current.actor else { throw APIError.denied }
                guard inScope() else { return }
                switch receipt.state {
                case "cancellation_requested":
                    notice = "Cancellation requested. Check model fit again to confirm the loaded model."
                case "superseded":
                    notice = "The selection or objective changed. Check model fit again."
                default:
                    throw APIError.invalidResponse
                }
            } catch {
                guard inScope() else { return }
                notice = "Cancellation could not be confirmed. The switch may still complete. Check model fit again."
            }
        }
    }

    @MainActor private func followTransition(_ current: ModelTransition) async {
        let epoch = generation
        let deadline = ContinuousClock.now.advanced(by: .seconds(240))
        func inScope() -> Bool {
            !Task.isCancelled && generation == epoch && transition == current &&
            view?.actor_id == current.actor && view?.workspace_id == workspace &&
            view?.id == current.objective && view?.version == current.version &&
            UUID(uuidString: id) == current.objective
        }
        do {
            while inScope(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .seconds(3))
                guard inScope() else { return }
                let data = try await api.templateCommand(workspace, current.actor, "modelTransition",
                    ["objective_id": current.objective.uuidString.lowercased(), "transition_id": current.id])
                let status = try JSONDecoder().decode(TransitionStatus.self, from: data)
                guard try await api.approvalIdentity() == current.actor else { throw APIError.denied }
                guard inScope() else { return }
                switch status.state {
                case .requested: transitionMessage = "Waiting for the supervisor…"; continue
                case .draining: transitionMessage = "Waiting for active requests to finish…"; continue
                case .loading: transitionMessage = "Loading the recommended model…"; continue
                case .ready: notice = "Model ready. Check model fit again before running."
                case .restored: notice = "Switch failed. The previous model was restored."
                case .superseded: notice = "The selection or objective changed. Check model fit again."
                case .failed: notice = "Switch failed. Check model fit before trying again."
                }
                transition = nil
                return
            }
            guard inScope() else { return }
            notice = "Tracking timed out. Check model fit to confirm the current selection."
        } catch {
            guard inScope() else { return }
            notice = "Switch status unavailable. Check access and model fit before trying again."
        }
        transition = nil
    }

    private func checkLocalRoute(_ saved: IntakeSnapshot, version: Int) {
        guard pending == nil, saved.workspace_id == workspace, saved.id == UUID(uuidString: id) else { return }
        let epoch = generation
        switchReview = nil; localPreview = nil
        notice = "Checking local model availability…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            do {
                let data = try await api.templateCommand(workspace, saved.actor_id, "modelRoute",
                    ["objective_id": saved.id.uuidString.lowercased()])
                let route = try JSONDecoder().decode(LocalRoutePreview.self, from: data)
                guard !route.capacity_reserved, ["cpu", "cuda"].contains(route.device),
                      ["llama.cpp", "transformers"].contains(route.engine),
                      route.input_tokens > 0, route.output_reserved > 0,
                      route.context_limit >= route.output_reserved,
                      route.input_tokens <= route.context_limit - route.output_reserved,
                      try await api.approvalIdentity() == saved.actor_id else { throw APIError.invalidResponse }
                try Task.checkCancellation()
                guard generation == epoch, view?.id == saved.id, view?.version == version,
                      view?.workspace_id == workspace, view?.actor_id == saved.actor_id,
                      UUID(uuidString: id) == saved.id else { return }
                guard route.objective_version == version else { throw APIError.invalidResponse }
                localPreview = route
                notice = "\(route.engine) · \(route.device.uppercased()) · \(route.input_tokens) input + \(route.output_reserved) output tokens within \(route.context_limit). No capacity reserved."
            } catch {
                if generation == epoch && !Task.isCancelled {
                    notice = "Could not confirm a compatible local model. Check access and availability."
                }
            }
        }
    }

    private func send(_ operation: String, _ values: [String: Any] = [:]) {
        guard pending == nil, let target = UUID(uuidString: id) else { return }
        citations = []
        let epoch = generation
        switchReview = nil; localPreview = nil
        transition = nil
        notice = operation == "propose" ? "Assessing deliverables and routes…" : "Reading objective state…"
        pending = Task {
            defer { if generation == epoch { pending = nil } }
            do {
                let actor = try await api.approvalIdentity()
                var rawContract = ""
                func request(_ operation: String, _ values: [String: Any] = [:]) async throws -> IntakeSnapshot {
                    var body = values
                    body["operation"] = operation
                    body["id"] = target.uuidString.lowercased()
                    let data = try await api.templateCommand(workspace, actor, "objectives", body)
                    let response = try JSONDecoder().decode(IntakeSnapshot.self, from: data)
                    let isLaunch = ["launch", "launch_preview"].contains(operation)
                    guard response.workspace_id == workspace, response.actor_id == actor, response.id == target,
                          isLaunch || !response.execution_authorized else { throw APIError.invalidResponse }
                    if isLaunch {
                        guard response.proposal_id?.uuidString.lowercased() == values["proposal_id"] as? String,
                              response.digest == values["digest"] as? String else { throw APIError.invalidResponse }
                    }
                    if response.intake != nil, let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let contract = envelope["intake"] as? [String: Any] {
                        let encoded = try JSONSerialization.data(withJSONObject: contract, options: [.prettyPrinted, .sortedKeys])
                        rawContract = String(decoding: encoded, as: UTF8.self)
                    }
                    return response
                }
                let result: IntakeSnapshot
                var reviewConflict = false
                do {
                    result = try await request(operation, values)
                } catch let conflict as APIConflict {
                    guard ["queue_tools", "tool_permission", "stop_tools", "save_remaining", "publish_tool_result", "save_tool_result"].contains(operation), generation == epoch,
                          let version = values["version"] as? Int else { throw conflict }
                    try Task.checkCancellation()
                    let updated = try await request("review_tools", ["version": version])
                    guard updated.version == version, updated.tool_review != nil, updated.proposals == nil
                    else { throw APIError.invalidResponse }
                    result = updated
                    reviewConflict = true
                }
                if operation == "source_options" {
                    guard let choices = result.reference_choices, choices.count <= 6,
                          let version = result.version, version == view?.version,
                          view?.actor_id == actor, view?.id == target,
                          try await api.approvalIdentity() == actor else { throw APIError.invalidResponse }
                    try Task.checkCancellation()
                    guard generation == epoch, UUID(uuidString: id) == target else { return }
                    for choice in choices {
                        guard let raw = choice["reference"], choice["label"]?.isEmpty == false,
                              let source = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                              source["kind"] as? String == "document",
                              let meta = source["retrieval"] as? [String: Any],
                              meta["objective_id"] as? String == target.uuidString.lowercased(),
                              meta["intake_version"] as? Int == version,
                              (meta["receipt_id"] as? String)?.isEmpty == false else { throw APIError.invalidResponse }
                    }
                    citations = choices
                    notice = choices.isEmpty ? "No new matching citations." : "Attach a chunk to save a new revision for review."
                    return
                }
                if operation == "save_tool_result" && !reviewConflict {
                    guard let outputs = result.tool_review?.results else { throw APIError.invalidResponse }
                    var saved = outputs.filter { $0.studio_copy?.saved == true }.map { ($0.id, $0.studio_copy?.digest) }
                    if let report = result.tool_review?.remaining?.report, report.studio_copy?.saved == true {
                        saved.append((report.id, report.studio_copy?.digest))
                    }
                    guard saved.count == 1, saved[0].0 == values["artifact_id"] as? String,
                          saved[0].1 == values["digest"] as? String,
                          result.version == values["version"] as? Int else { throw APIError.invalidResponse }
                    try Task.checkCancellation()
                    guard try await api.approvalIdentity() == actor, generation == epoch else { return }
                    view = result
                    notice = ""
                    return
                }
                if operation == "save_answer" || operation == "save_referenced_answer" {
                    try Task.checkCancellation()
                    guard try await api.approvalIdentity() == actor, generation == epoch else { return }
                    let referenced = operation == "save_referenced_answer"
                    let reviewed = referenced ? view?.reference_copy : view?.studio_copy
                    guard let copy = referenced ? result.reference_copy : result.studio_copy,
                          copy.saved, copy.id == reviewed?.id,
                          copy.digest == values["digest"] as? String, result.version == values["version"] as? Int
                    else { throw APIError.invalidResponse }
                    view = result
                    notice = ""
                    return
                }
                let history: IntakeSnapshot
                let intake: IntakeSnapshot
                let isLaunch = ["launch", "launch_preview"].contains(operation)
                if isLaunch || ["clarify_candidate", "invalidate_candidate", "clarify_released", "choose_release_note"].contains(operation) {
                    intake = try await request("read")
                    history = try await request("plans")
                } else if result.proposals != nil {
                    history = result
                    intake = try await request("read")
                } else {
                    intake = result
                    history = try await request("plans")
                }
                try Task.checkCancellation()
                guard generation == epoch, try await api.approvalIdentity() == actor else { return }
                retainedContract = rawContract
                revisionText = rawContract
                view = intake; proposals = history.proposals ?? []; evaluations = history.evaluations ?? []
                answers = [:]
                notice = reviewConflict ? "Action unconfirmed. Check the refreshed run, permissions and saved results before taking another action." : ""
                launch = isLaunch ? result : nil
            } catch {
                if generation == epoch && !Task.isCancelled {
                    if operation == "source_options" {
                        notice = "Citation search unavailable. Check the current objective before trying again."
                        return
                    }
                    view = nil; proposals = []; evaluations = []; answers = [:]; launch = nil
                    notice = "Objective state unconfirmed. Read the saved ID and history before another action."
                }
            }
        }
    }
}

import Foundation
import Security
import CryptoKit

let knowledgeTextTypes = [
    "txt":"text/plain", "md":"text/markdown", "csv":"text/csv", "json":"application/json"
]
let previewExtensions = ["docx","odt","ods","odp","pdf","png","xlsx","pptx"]

enum APIError: Error { case configuration, invalidResponse, denied, unavailable }
struct APIConflict: Error {}

// Foundation decoders discard repeated fields. Check each object before binding
// a receipt or explicit plan. The typed decoder still validates its schema.
func checkedJSON(_ data: Data) throws -> Data {
    guard String(data: data, encoding: .utf8) != nil else { throw APIError.invalidResponse }
    let bytes = Array(data)
    var scopes: [Set<String>] = []
    var i = 0
    let decoder = JSONDecoder()
    while i < bytes.count {
        switch bytes[i] {
        case 123, 91:
            guard scopes.count < 128 else { throw APIError.invalidResponse }
            scopes.append([])
        case 125, 93:
            guard scopes.popLast() != nil else { throw APIError.invalidResponse }
        case 34:
            let start = i
            i += 1
            while i < bytes.count && bytes[i] != 34 {
                i += bytes[i] == 92 ? 2 : 1
            }
            guard i < bytes.count else { throw APIError.invalidResponse }
            var next = i + 1
            while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
            if next < bytes.count && bytes[next] == 58 {
                let key = try decoder.decode(String.self, from: Data(bytes[start...i]))
                guard !scopes.isEmpty else { throw APIError.invalidResponse }
                let index = scopes.count - 1
                guard scopes[index].insert(key).inserted else { throw APIError.invalidResponse }
            }
        default:
            break
        }
        i += 1
    }
    guard scopes.isEmpty else { throw APIError.invalidResponse }
    return data
}

struct NativeSession: Codable {
    let access: String
    let refresh: String
    let expiresAt: Date
}
private struct TokenReply: Decodable {
    let access_token: String
    let refresh_token: String
    let expires_in: Int
}

struct Workspace: Codable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let kind: String
    let organization_id:UUID?
    init(id:UUID,name:String,kind:String,organization_id:UUID?=nil){self.id=id;self.name=name;self.kind=kind;self.organization_id=organization_id}
}
struct Membership: Codable, Identifiable, Hashable {
    let workspace_id: UUID
    let role: String
    let status: String
    let workspaces: Workspace?
    var id: UUID { workspace_id }
}
private struct WorkspaceReply: Decodable { let workspaces: [Membership] }
struct LocalAgentStep: Decodable {
    let role: String
    let task_id: String?
    let after: [String]?
    let tool: String?
    let invocation_id: UUID?
}

struct ChatReply: Decodable {
    let text: String
    let cost_status: String
    let steps: [LocalAgentStep]?
    let incomplete_tasks: [String]?
    let explicit: Bool?
}
struct LocalCompletion: Decodable {
    let model: String
    let text: String
    let finish_reason: String
    let prompt_tokens: Int
    let completion_tokens: Int
    let cost_status: String
}

struct ObjectiveActivity: Decodable, Identifiable {
    let id: String
    let role: String
    let state: String
    var valid: Bool {
        id.range(of: "^[a-z][a-z0-9_-]{0,23}$", options: .regularExpression) != nil &&
        ["pending", "running", "completed", "incomplete", "skipped"].contains(state) &&
        ["chat", "draft", "review", "finalize", "analyze", "outline", "critique", "compose", "tool"].contains(role)
    }
}

struct LocalCitation: Decodable {
    let id: UUID
    let kind: String
    let revision: String?
    let ordinal: Int?
}

struct LocalPolicy: Codable, Equatable {
    static let specialties = ["analyze","outline","compose","critique"]
    var roles = specialties
    var support_tokens = 768
    var parallelism = 2

    var valid: Bool {
        Set(roles).count == roles.count && roles.allSatisfy { Self.specialties.contains($0) }
            && (0...768).contains(support_tokens) && (1...2).contains(parallelism)
    }
}

struct LocalToolGrant:Decodable,Equatable {
    let agent,tool:String
    func allowed(_ policy:LocalPolicy?)->Bool {
        guard let policy else {return false}
        return (agent=="answer" || policy.roles.contains(agent)) && ["sha256","text_stats","line_diff"].contains(tool)
    }
}

struct LocalMixedNode: Codable, Equatable, Identifiable {
    let id: String
    let role: String
    let after: [String]
    let objective: String?
    let agent: String?
    let tool: String?
    let consent: Bool?
}
struct LocalMixedPlan: Codable, Equatable {
    let explicit: Bool
    let tasks: [LocalMixedNode]
    static let example = """
{"explicit":true,"tasks":[{"id":"inspect","role":"tool","agent":"analyze","tool":"text_stats","after":[],"consent":true},{"id":"review","role":"analyze","objective":"Explain the inspection results","after":["inspect"]},{"id":"digest","role":"tool","agent":"answer","tool":"sha256","after":["review"],"consent":true}]}
"""
    func valid(_ policy: LocalPolicy?) -> Bool {
        guard explicit, let policy, policy.valid, (1...3).contains(tasks.count),
              tasks.contains(where: { $0.role == "tool" }),
              tasks.filter({$0.role != "tool"}).count <= policy.support_tokens else { return false }
        var seen = Set<String>()
        for node in tasks {
            guard node.id.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression) != nil,
                  !["plan","answer"].contains(node.id), !seen.contains(node.id), node.after.count <= 2,
                  Set(node.after).count == node.after.count, Set(node.after).isSubset(of:seen) else { return false }
            if node.role == "tool" {
                guard node.objective == nil, node.consent == true, let agent=node.agent, let tool=node.tool,
                      LocalToolGrant(agent:agent,tool:tool).allowed(policy) else {return false}
            } else {
                guard policy.roles.contains(node.role), let objective=node.objective,
                      !objective.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, objective.unicodeScalars.count <= 220,
                      node.agent == nil, node.tool == nil, node.consent == nil else {return false}
            }
            seen.insert(node.id)
        }
        return true
    }
    static func parse(_ json:String, policy:LocalPolicy) -> LocalMixedPlan? {
        guard json.utf8.count <= 8192,
              let plan=try? JSONDecoder().decode(Self.self,from:checkedJSON(Data(json.utf8))), plan.valid(policy),
              let raw=try? JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
              Set(raw.keys)==Set(["explicit","tasks"]), let nodes=raw["tasks"] as? [[String:Any]],
              nodes.allSatisfy({Set($0.keys)==Set(($0["role"] as? String)=="tool"
                  ? ["id","role","after","agent","tool","consent"] : ["id","role","after","objective"])})
        else {return nil}
        return plan
    }
}
struct LocalNodeToolActivity: Decodable, Identifiable {
    let task_id, agent, tool, payload_digest, expires_at, state: String
    let invocation_id: UUID?
    let dispatched_at, revoked_at: String?
    var id: String { task_id }
    var canRevoke: Bool { ["available","requested"].contains(state) && dispatched_at == nil && revoked_at == nil }
    var label: String { state == "requested" && dispatched_at != nil ? "outcome unresolved" : state }
    func valid(node:LocalMixedNode,digest:String) -> Bool {
        node.id == task_id && node.agent == agent && node.tool == tool && payload_digest == digest &&
        ["available","requested","returned","rejected","revoked","expired"].contains(state) &&
        (!["requested","returned","rejected"].contains(state) || invocation_id != nil) &&
        (dispatched_at == nil || invocation_id != nil) &&
        ((state == "revoked") == (revoked_at != nil)) &&
        (revoked_at == nil || dispatched_at == nil) &&
        (state != "returned" || dispatched_at != nil)
    }
}

struct LocalModelRoute: Decodable {
    let mode:String
    let alias:String
    let engine:String?
    let artifact_digest:String?
    let inventory_digest:String?
    let revision:String?
    let device:String?
    let device_identity:String?
    let max_output:Int?
    var valid:Bool {
        if mode=="legacy" {return alias=="thinkframe-local" && engine==nil && artifact_digest==nil && inventory_digest==nil && revision==nil && device==nil && device_identity==nil && max_output==nil}
        guard mode=="registered",let engine,["llama.cpp","transformers"].contains(engine),
              let artifact_digest,artifact_digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              let inventory_digest,inventory_digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              let revision,revision.range(of:"^[a-zA-Z0-9._-]{1,80}$",options:.regularExpression) != nil,
              let device,let device_identity,let max_output,(1...512).contains(max_output) else {return false}
        return ((device=="cpu" && device_identity=="cpu") ||
                (device=="cuda" && device_identity.range(of:"^GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$",options:.regularExpression) != nil &&
                    device_identity != "GPU-00000000-0000-0000-0000-000000000000")) &&
                alias=="thinkframe-local-"+artifact_digest+"-"+(engine=="llama.cpp" ? "llama":"transformers")+"-"+device_identity
    }
}
struct LocalPromptBudget: Decodable {
    struct Receipt: Decodable {
        let run_id: UUID
        let node, state: String
        let input_tokens, output_tokens: Int
        let actual_output_tokens: Int?
        let blocked_reason: String?

        var label: String {
            var line = "\(node) · \(state) · \(input_tokens) input reserved · \(output_tokens) output reserved"
            if let used = actual_output_tokens { line += " · \(used) output used" }
            if let reason = blocked_reason { line += " · " + reason }
            return line
        }
    }
    let input_remaining, output_remaining: Int
    let input_reserved, output_reserved: Int
    let input_limit, output_limit: Int
    let nodes: [Receipt]

    var summary: String {
        let used = nodes.reduce(0) { $0 + ($1.actual_output_tokens ?? 0) }
        let held = nodes.reduce(0) { $0 + ($1.state == "settled" ? 0 : $1.output_tokens) }
        return "This run · \(used) output tokens confirmed · \(held) reserved without a final count"
    }

    var unresolved: Bool {
        nodes.contains { $0.state == "dispatched" || $0.state == "uncertain" }
    }

    func valid(_ run: UUID) -> Bool {
        guard (1...65536).contains(input_limit), (1...5120).contains(output_limit),
              (0...input_limit).contains(input_reserved), (0...output_limit).contains(output_reserved),
              input_remaining == input_limit - input_reserved,
              output_remaining == output_limit - output_reserved,
              nodes.count <= 16, Set(nodes.map(\.node)).count == nodes.count else { return false }
        // Check bounds before adding untrusted integer fields.
        let validNodes = nodes.allSatisfy { item in
            item.run_id == run && (1...4096).contains(item.input_tokens) &&
            item.node.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression) != nil &&
            ["reserved","published","preflight","dispatched","settled","uncertain"].contains(item.state) &&
            (1...512).contains(item.output_tokens) &&
            (item.state == "settled") == (item.actual_output_tokens != nil) &&
            (item.actual_output_tokens.map { (1...item.output_tokens).contains($0) } ?? true)
        }
        return validNodes && nodes.reduce(0, { $0 + $1.input_tokens }) <= input_reserved &&
            nodes.reduce(0, { $0 + $1.output_tokens }) <= output_reserved
    }
}

struct LocalRun: Decodable, Identifiable {
    let prompt_accounting: LocalPromptBudget?
    let model_route:LocalModelRoute?
    let explicit_plan: LocalMixedPlan?
    let node_tool_activity: [LocalNodeToolActivity]?

    let grant:LocalToolGrant?
    let tool_state:String?
    let tool_invocation:UUID?
    let tool_task_id:String?
    let tool_payload_digest:String?
    let tool_dispatched_at:String?
    let tool_revoked_at:String?
    var canRevokeTool: Bool { active && grant != nil && tool_revoked_at == nil && tool_dispatched_at == nil && (tool_invocation == nil || (tool_task_id != nil && tool_state == "requested")) }
    let policy: LocalPolicy?
    let knowledge_refs: [LocalCitation]?
    let activity: [ObjectiveActivity]?
    let id: UUID
    let actor_id: UUID
    let resource_id: UUID
    let workspace_id: UUID
    let kind: String
    let state: String
    let mode: String
    let prompt: String
    let parent_id: UUID?
    let result: ChatReply?
    let error_code: String?
    var active: Bool { state == "queued" || state == "running" }
    func validate(workspace: UUID) throws {
        if let plan=explicit_plan {
            let nodes=plan.tasks.filter{$0.role=="tool"}
            let grants=node_tool_activity ?? []
            let digest=SHA256.hash(data:Data(prompt.utf8)).map{String(format:"%02x",$0)}.joined()
            guard mode=="team", grant==nil, parent_id==nil, plan.valid(policy), grants.count==nodes.count,
                  zip(grants,nodes).allSatisfy({$0.0.valid(node:$0.1,digest:digest)}),
                  result == nil || result?.explicit == true else {throw APIError.invalidResponse}
            if let result {
                for step in result.steps ?? [] where step.role=="tool" {
                    guard grants.contains(where:{$0.task_id==step.task_id && $0.tool==step.tool &&
                        $0.invocation_id==step.invocation_id && $0.state=="returned"}) else {throw APIError.invalidResponse}
                }
            }
        } else if node_tool_activity != nil || result?.explicit == true {throw APIError.invalidResponse}
        guard prompt_accounting?.valid(id) ?? true, model_route?.valid ?? true, (model_route?.max_output ?? 512)>=max_output,
              grant?.allowed(policy) ?? true, (tool_invocation==nil)==(tool_state==nil),
              tool_state.map({grant != nil && ["requested","returned","rejected"].contains($0)}) ?? true,
              (tool_task_id == nil) == (tool_payload_digest == nil),
              tool_task_id.map({ $0.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression) != nil }) ?? true,
              tool_payload_digest.map({ $0.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil }) ?? true,
              tool_dispatched_at == nil || tool_task_id != nil,
              tool_revoked_at == nil || grant != nil,
              policy.map({ $0.valid && mode == "team" }) ?? true,
              id == resource_id, workspace_id == workspace, kind == "local_chat",
              (knowledge_refs?.count ?? 0) <= 6,
              knowledge_refs?.allSatisfy({ ref in
                ref.kind == "memory" || (ref.kind == "document" && (0...511).contains(ref.ordinal ?? -1)
                  && ref.revision?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil)
              }) ?? true,
              activity.map({ rows in
                  (1...4).contains(rows.count) && rows.last?.id == "answer" &&
                  Set(rows.map(\.id)).count == rows.count && rows.allSatisfy(\.valid)
              }) ?? true,
              ["chat","team"].contains(mode),
              ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(state),
              prompt.utf8.count <= 4000,
              (state == "succeeded") == (result != nil),
              result.map({
                  $0.cost_status == "local_no_provider_charge" && $0.text.utf8.count <= 12000
                  && ($0.steps?.count ?? 0) <= 4 && ($0.incomplete_tasks?.count ?? 0) <= 3
              }) ?? true
        else { throw APIError.invalidResponse }
    }
}
struct GeminiConnection: Decodable {
    let state: String
    let revision: Int
    let model_id: String?
    let inference_enabled: Bool
    func validate() throws {
        guard ["disconnected","pending_verification","credential_verified","verification_expired"].contains(state),
              (0...2147483647).contains(revision), !inference_enabled,
              model_id.map({ $0.range(of: "^models/[a-zA-Z0-9._-]{1,193}$", options: .regularExpression) != nil }) ?? true
        else { throw APIError.invalidResponse }
    }
}
struct GeminiUsage: Decodable {
    let input_tokens: Int
    let output_tokens: Int
    let total_tokens: Int
    let cost_status: String
}
struct GeminiObjectiveBudget: Decodable {
    let limit: Int
    let reserved: Int
    let released: Int
    let support_limit: Int
    let support_reserved: Int
}

struct RetainedGeminiObjective: Decodable {
    struct Entry: Decodable, Identifiable {
        let id: UUID
        let node: String
        let state: String
        let created_at: String
        let expires_at: String
        let answer_state: String
        let receipt_id: UUID?
        let released_output_tokens: Int?
    }
    let root_id: UUID
    let actor_id: UUID
    let workspace_id: UUID
    let root_status: String
    let entries: [Entry]
    var deletable: Bool {
        entries.allSatisfy { ["succeeded","failed","cancelled"].contains($0.state) && $0.answer_state != "accounting_pending" }
    }
    func validate(workspace: UUID, root: UUID, actor: UUID) throws {
        guard workspace_id == workspace, root_id == root, actor_id == actor,
              ["retained","unavailable"].contains(root_status),
              (1...4).contains(entries.count),
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.node)).count == entries.count,
              entries.contains(where: { $0.id == root }) == (root_status == "retained")
        else { throw APIError.invalidResponse }
        for row in entries {
            guard row.node.range(of:"^[a-z][a-z0-9_-]{0,23}$",options:.regularExpression) != nil,
                  ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(row.state),
                  ["not_available","accounting_pending","available"].contains(row.answer_state),
                  (row.answer_state == "available") == (row.released_output_tokens != nil),
                  row.released_output_tokens.map({ (1...512).contains($0) && row.state == "succeeded" }) ?? true,
                  row.answer_state == "available" || row.receipt_id == nil
            else { throw APIError.invalidResponse }
        }
    }
}

struct GeminiObjectiveTokenBudget: Decodable {
    let workspace_id,actor_id,root_id:UUID
    let input_limit,total_limit,input_reserved,total_reserved,input_charged,total_charged,verified_input,verified_total,reservations,unsettled:Int
    let within_limit:Bool
    func valid(workspace:UUID,actor:UUID,root:UUID) -> Bool {
        workspace_id==workspace && actor_id==actor && root_id==root &&
        (1...3999996).contains(input_limit) && (2...4001280).contains(total_limit) &&
        (1...1280).contains(total_limit-input_limit) &&
        (1...4000000).contains(input_reserved) && (2...4000000).contains(total_reserved) &&
        (0...input_reserved).contains(input_charged) && (0...total_reserved).contains(total_charged) &&
        (0...input_charged).contains(verified_input) && (0...total_charged).contains(verified_total) &&
        input_reserved<=total_reserved && input_charged<=total_charged && verified_input<=verified_total &&
        (1...4).contains(reservations) && (0...reservations).contains(unsettled) &&
        within_limit==(input_charged<=input_limit && total_charged<=total_limit)
    }
}

struct GeminiObjective: Decodable {
    let token_budget: GeminiObjectiveTokenBudget?
    let budget: GeminiObjectiveBudget?
    let local_job: UUID?
    let local_outcome: String?
    let reason: String?
    struct Step: Decodable {
        let node: String
        let role: String
        let run: GeminiRun
    }
    struct Proposal: Decodable, Equatable {
        let id: UUID?
        let sources:[UUID]
        let prompt: String
        let digest: String
        let model_id: String
        let max_output: Int
        let role: String
    }
    let workspace_id: UUID
    let actor_id: UUID
    let root_id: UUID
    let task: String
    let steps: [Step]
    let status: String
    let next: Proposal?
    struct Siblings: Decodable {
        let revision: Int
        let children: [Proposal]
    }
    let siblings: Siblings?

    func validate(workspace: UUID, root: UUID) throws {
        guard (local_job != nil) == (local_outcome == "queued"),
              local_outcome.map({ ["pending","queued","expired","unavailable"].contains($0) }) ?? true,
              reason.map({ ["stopped","missing_request","budget_unavailable"].contains($0) && status == "blocked" }) ?? true,
              workspace_id == workspace, root == root_id, steps.first?.run.id == root,
              (1...4).contains(steps.count), (1...2400).contains(task.utf8.count),
              ["waiting","ready","completed","blocked"].contains(status),
              (status == "ready") == (next != nil) else { throw APIError.invalidResponse }
        for step in steps {
            try step.run.validate(workspace: workspace)
            guard step.run.actor_id == actor_id, step.run.model_id == steps.first?.run.model_id,
                  next == nil || step.run.answer_state == "available" else { throw APIError.invalidResponse }
        }
        if let tokens=token_budget {
            guard tokens.valid(workspace:workspace,actor:actor_id,root:root),
                  tokens.within_limit || status != "ready" else {throw APIError.invalidResponse}
        }
        if let budget {
            guard (1...1280).contains(budget.limit), (0...768).contains(budget.support_limit),
                  (1...512).contains(budget.limit - budget.support_limit),
                  (0...budget.limit).contains(budget.reserved), (0...budget.reserved).contains(budget.released),
                  (0...budget.support_limit).contains(budget.support_reserved),
                  budget.reserved == steps.reduce(0, { $0 + $1.run.max_output }),
                  budget.released == steps.reduce(0, { $0 + ($1.run.usage?.output_tokens ?? 0) }),
                  budget.support_reserved == steps.reduce(0, { $0 + ($1.node == "answer" ? 0 : $1.run.max_output) }),
                  next.map({ budget.reserved + $0.max_output <= budget.limit }) ?? true
            else { throw APIError.invalidResponse }
        }
        if let pair=siblings {
            guard status=="ready", let next, let budget, (1...2147483646).contains(pair.revision),
                  pair.children.count==2, pair.children.first==next,
                  let first=pair.children.first?.id, let last=pair.children.last?.id,
                  first != last, pair.children[0].digest != pair.children[1].digest,
                  pair.children.allSatisfy({ child in
                      child.id != nil && !steps.contains(where:{$0.run.id==child.id}) &&
                      ["analyze","outline","critique","compose","chat"].contains(child.role) &&
                      child.model_id==steps.first?.run.model_id && (1...256).contains(child.max_output) &&
                      (1...4000).contains(child.prompt.utf8.count) &&
                      child.digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil &&
                      child.sources.count<=3 && Set(child.sources).count==child.sources.count &&
                      child.sources.allSatisfy({id in steps.contains{$0.run.id==id && $0.run.answer_state=="available"}})
                  }),
                  budget.reserved+pair.children.reduce(0,{$0+$1.max_output})<=budget.limit,
                  budget.support_reserved+pair.children.reduce(0,{$0+$1.max_output})<=budget.support_limit
            else {throw APIError.invalidResponse}
        }
        if let next {
            guard next.sources.count<=3,Set(next.sources).count==next.sources.count,
                  next.sources.allSatisfy({id in steps.contains{$0.run.id==id}}),
                  (1...4000).contains(next.prompt.utf8.count), (1...512).contains(next.max_output),
                  next.model_id == steps.first?.run.model_id,
                  next.digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
            else { throw APIError.invalidResponse }
        }
    }
}

struct GeminiAlternative: Decodable {
    let samples, remaining_requests, median_ms, median_first_ms, median_tokens, length_stops: Int?
    let model_id: String
    let input_bound: Int
    let digest: String
}

private struct GeminiOptions: Decodable {
    let priority:String
    let actor_id: UUID
    let workspace_id: UUID
    let source_id: UUID
    let prompt: String
    let max_output: Int
    let options: [GeminiAlternative]
}

struct ReviewedChatTurn: Decodable {
    let workspace_id, actor_id, id, source_id: UUID
    let action, model_id, prompt, binding, destination, decision: String
    let max_output: Int
}

struct GeminiRun: Decodable, Identifiable {
    struct Receipt: Decodable {
        let id,request_id: UUID
        let verified_at,recorded_at: String
        let release_delay_ms: Int
        var summary:String {
            "Receipt " + id.uuidString + " · verified " + verified_at + " · recorded " + recorded_at + " · " + String(release_delay_ms) + " ms after answer"
        }
    }
    let receipt:Receipt?
    struct Timing: Decodable {
        let first_delta_ms: Int
        let stream_ms: Int
        let finish_reason: String
    }
    let timing: Timing?
    let queue_to_answer_ms: Int?
    let id: UUID
    let actor_id: UUID
    let workspace_id: UUID
    let kind: String
    let state: String
    let prompt: String
    let model_id: String
    let max_output: Int
    let answer_state: String
    let answer: String?
    let usage: GeminiUsage?
    let error_code: String?
    var active: Bool { state == "queued" || state == "running" }
    func validate(workspace: UUID) throws {
        guard workspace_id == workspace, kind == "gemini_chat",
              ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(state),
              ["not_available","accounting_pending","available"].contains(answer_state),
              (1...4000).contains(prompt.utf8.count), (1...512).contains(max_output),
              model_id.range(of: "^models/[a-zA-Z0-9._-]{1,193}$", options: .regularExpression) != nil
        else { throw APIError.invalidResponse }
        if let receipt {
            guard answer_state=="available",receipt.request_id==id,
                  (0...9_007_199_254_740_991).contains(receipt.release_delay_ms)
            else {throw APIError.invalidResponse}
        }
        if let queue_to_answer_ms, queue_to_answer_ms < 0 { throw APIError.invalidResponse }
        if let timing {
            guard answer_state == "available", (0...120000).contains(timing.stream_ms),
                  (0...timing.stream_ms).contains(timing.first_delta_ms),
                  ["stop","length"].contains(timing.finish_reason) else { throw APIError.invalidResponse }
        }
        if answer_state == "available" {
            guard state == "succeeded", let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  answer.utf8.count <= 12000, let usage, usage.cost_status == "zero_verified",
                  (0...1000000).contains(usage.input_tokens), (1...max_output).contains(usage.output_tokens),
                  (1...1000000).contains(usage.total_tokens),
                  usage.total_tokens >= usage.input_tokens + usage.output_tokens
            else { throw APIError.invalidResponse }
        } else {
            guard answer == nil, usage == nil, (state == "succeeded") == (answer_state == "accounting_pending")
            else { throw APIError.invalidResponse }
        }
    }
}

private struct CancelReply: Decodable { let status: String }
private struct ForgetReply: Decodable { let removed: Bool }

private enum SecureSession {
    static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.thinkframe.mobile.session",
        kSecAttrAccount as String: "current"
    ]
    static func read() throws -> NativeSession? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw APIError.unavailable }
        return try JSONDecoder().decode(NativeSession.self, from: data)
    }
    static func save(_ session: NativeSession) throws {
        let data = try JSONEncoder().encode(session)
        let values: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw APIError.unavailable }
        } else if status != errSecSuccess { throw APIError.unavailable }
    }
    static func clear() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APIError.unavailable }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor NativeAPI {
    private let delegate = NoRedirect()
    private func makeHTTP(requestTimeout:TimeInterval,resourceTimeout:TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
    private lazy var http = makeHTTP(requestTimeout:75,resourceTimeout:80)
    private lazy var semanticHTTP = makeHTTP(requestTimeout:80,resourceTimeout:80)
    private lazy var localDocumentsHTTP = makeHTTP(requestTimeout:100,resourceTimeout:100)
    private var current: NativeSession?
    private var generation = UUID()
    private var renewal: Task<Void, Error>?

    private func invalidateRenewal() {
        generation = UUID()
        renewal?.cancel()
        renewal = nil
    }

    func integrationLink() throws -> URL {
        try endpoint("ThinkFrameBrowserOrigin", path:"/app/integrations")
    }

    func connectorLink(workspace:UUID,actor:UUID,connector:String,intent:String,revision:Int,credentialRevision:Int?) async throws -> URL {
        guard try await approvalIdentity()==actor, ["github","orcid"].contains(connector),
              ["connect","reauthorize"].contains(intent), (0..<2147483647).contains(revision),
              intent != "reauthorize" || (connector=="github" && credentialRevision.map({(0..<2147483647).contains($0)})==true),
              intent != "connect" || credentialRevision==nil else { throw APIError.denied }
        var query=[URLQueryItem(name:"connector",value:connector),URLQueryItem(name:"intent",value:intent),
            URLQueryItem(name:"workspace_id",value:workspace.uuidString.lowercased()),URLQueryItem(name:"actor_id",value:actor.uuidString.lowercased()),
            URLQueryItem(name:"revision",value:String(revision))]
        if let credentialRevision {query.append(URLQueryItem(name:"credential_revision",value:String(credentialRevision)))}
        return try endpoint("ThinkFrameBrowserOrigin",path:"/app/integrations",query:query)
    }

    func accountLink(register: Bool) throws -> URL {
        try endpoint("ThinkFrameBrowserOrigin", path: register ? "/signup" : "/forgot-password")
    }

    private var unlockedDraft: DraftScope?
    private func configured(_ key: String) throws -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { throw APIError.configuration }
        return value
    }
    private func endpoint(_ config: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var url = URLComponents(string: try configured(config)),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              (url.path == "" || url.path == "/"), url.query == nil, url.fragment == nil else { throw APIError.configuration }
        url.path = path
        if !query.isEmpty { url.queryItems = query }
        guard let result = url.url else { throw APIError.configuration }
        return result
    }
    private func publicKey() throws -> String {
        let key = try configured("ThinkFrameSupabasePublicKey")
        // Only the modern publishable key is accepted by native clients.
        guard key.hasPrefix("sb_publishable_"), key.count <= 512, key.count > 15 else { throw APIError.configuration }
        return key
    }
    private func request(_ url: URL, method: String = "GET", bearer: String? = nil,
                         key: String? = nil, body: [String: Any]? = nil) async throws -> Data {
        let epoch=generation
        let operation=body?["operation"] as? String
        let localDocuments=method=="POST" && url.path=="/v1/local/runs" && operation=="submit" && (body?["use_documents"] as? Bool)==true
        let vectorSearch=method=="POST" && url.path=="/v1/knowledge" && operation=="search" &&
            ["vector","hybrid"].contains(body?["method"] as? String ?? "")
        let discovery = body?["discovery"] as? [String: Any]
        let objectiveSearch = method == "POST" && url.path == "/v1/intelligence/objectives" &&
            operation == "source_options" && (discovery?["confirmed"] as? Bool) == true &&
            ["vector", "hybrid"].contains(discovery?["method"] as? String ?? "")
        let hostedContext=method=="POST" && url.path=="/v1/gemini/chats" &&
            ["context_preview","context_submit"].contains(operation ?? "") &&
            ["vector","hybrid"].contains(body?["method"] as? String ?? "") &&
            !(body?["document_query"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        let providerChat = method=="POST" && url.path=="/v1/providers/chat"
        let deadline:TimeInterval?=localDocuments ? 100 : (vectorSearch || objectiveSearch || hostedContext || providerChat ? 80:nil)
        let transport=localDocuments ? localDocumentsHTTP : (vectorSearch || objectiveSearch || hostedContext || providerChat ? semanticHTTP:http)
        // Each selected request retains its original bearer and one total resource
        // deadline. A timeout never retries or implies that admission did not occur.
        if deadline != nil {try Task.checkCancellation()}
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let deadline {request.timeoutInterval=deadline}
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let key { request.setValue(key, forHTTPHeaderField: "apikey") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body,
                options:url.path == "/v1/chat/copies" ? [.withoutEscapingSlashes] : [])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, response) = try await transport.bytes(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.invalidResponse }
        if status == 401 || status == 403 { throw APIError.denied }
        if status == 409 { throw APIConflict() }
        guard (200...299).contains(status) else { throw APIError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_097_152 else { throw APIError.invalidResponse }
            data.append(byte)
        }
        if deadline != nil {
            try Task.checkCancellation()
            guard generation==epoch else {throw APIError.denied}
        }
        if status == 204 && data.isEmpty { return data }
        return try checkedJSON(data)
    }
    private func token(grant: String, body: [String: Any], generation expected: UUID) async throws {
        guard generation == expected else { throw APIError.denied }
        let url = try endpoint("ThinkFrameSupabaseOrigin", path: "/auth/v1/token",
                               query: [URLQueryItem(name: "grant_type", value: grant)])
        let data = try await request(url, method: "POST", key: publicKey(), body: body)
        let reply = try JSONDecoder().decode(TokenReply.self, from: data)
        try saveTokens(reply, generation:expected)
    }
    private func saveTokens(_ reply: TokenReply, generation expected: UUID) throws {
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 16384 && value.utf8.allSatisfy { (33...126).contains($0) }
        }
        guard valid(reply.access_token), valid(reply.refresh_token), (1...86400).contains(reply.expires_in) else { throw APIError.invalidResponse }
        let session = NativeSession(access: reply.access_token, refresh: reply.refresh_token,
                                    expiresAt: Date().addingTimeInterval(TimeInterval(reply.expires_in)))
        try Task.checkCancellation()
        guard generation == expected else { throw APIError.denied }
        try SecureSession.save(session)
        current = session
    }
    private func authenticators(_ bearer:String) async throws -> (UUID,[UUID]) {
        struct Identity:Decodable {
            struct Factor:Decodable {let id:UUID;let factor_type,status:String}
            let id:UUID
            let email_confirmed_at:String?
            let is_anonymous:Bool?
            let factors:[Factor]?
        }
        let data=try await request(endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/user"),
                                   bearer:bearer,key:publicKey())
        let user=try JSONDecoder().decode(Identity.self,from:data)
        guard user.email_confirmed_at != nil, user.is_anonymous != true else {throw APIError.denied}
        return (user.id,(user.factors ?? []).filter{$0.status=="verified" && $0.factor_type=="totp"}.map{$0.id})
    }

    func authenticators() async throws -> (UUID,[UUID]) {
        let epoch=generation
        let result=try await authenticators(access())
        guard epoch==generation else {throw APIError.denied}
        return result
    }

    func verifyAuthenticator(actor:UUID,factor:UUID,code:String,others:Bool) async throws {
        struct Challenge:Decodable {let id:UUID}
        struct Claims:Decodable {let sub:UUID;let aal:String}
        guard code.utf8.count==6,code.utf8.allSatisfy({(48...57).contains($0)}) else {throw APIError.configuration}
        let epoch=generation
        let bearer=try await access()
        let identity=try await authenticators(bearer)
        guard epoch==generation,identity.0==actor,identity.1.contains(factor) else {throw APIError.denied}
        let path="/auth/v1/factors/"+factor.uuidString.lowercased()
        let data=try await request(endpoint("ThinkFrameSupabaseOrigin",path:path+"/challenge"),method:"POST",
                                   bearer:bearer,key:publicKey(),body:[:])
        let challenge=try JSONDecoder().decode(Challenge.self,from:data)
        guard epoch==generation,current?.access==bearer else {throw APIError.denied}
        let response=try await request(endpoint("ThinkFrameSupabaseOrigin",path:path+"/verify"),method:"POST",
            bearer:bearer,key:publicKey(),body:["challenge_id":challenge.id.uuidString.lowercased(),"code":code])
        let result=try JSONDecoder().decode(TokenReply.self,from:response)
        let confirmed=try await authenticators(result.access_token)
        let parts=result.access_token.split(separator:".")
        guard parts.count==3,confirmed.0==actor,confirmed.1.contains(factor) else {throw APIError.denied}
        var payload=String(parts[1]).replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        while !payload.utf8.count.isMultiple(of:4) {payload+="="}
        guard let json=Data(base64Encoded:payload) else {throw APIError.invalidResponse}
        let claims=try JSONDecoder().decode(Claims.self,from:json)
        guard claims.sub==actor,claims.aal=="aal2",epoch==generation,current?.access==bearer,renewal==nil else {throw APIError.denied}
        try saveTokens(result,generation:epoch)
        if others {
            _=try await request(endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/logout",
                query:[URLQueryItem(name:"scope",value:"others")]),method:"POST",bearer:result.access_token,key:publicKey())
        }
    }

    func restore() throws -> Bool {
        invalidateRenewal()
        current = try SecureSession.read()
        return current != nil
    }
    func signIn(email: String, password: String) async throws {
        unlockedDraft = nil
        guard !email.isEmpty, email.utf8.count <= 320, !password.isEmpty, password.utf8.count <= 1024 else { throw APIError.configuration }
        invalidateRenewal()
        try await token(grant: "password", body: ["email": email, "password": password], generation:generation)
    }
    private func access() async throws -> String {
        guard let session = current else { throw APIError.denied }
        let epoch = generation
        if session.expiresAt.timeIntervalSinceNow <= 60 {
            // Actor methods can interleave at await. Share exactly one rotation
            // and never let an old request clear or restore a newer session.
            if renewal == nil {
                renewal = Task {
                    defer { if generation == epoch { renewal = nil } }
                    do {
                        try await token(grant:"refresh_token", body:["refresh_token":session.refresh], generation:epoch)
                    } catch {
                        if generation == epoch {
                            current = nil
                            unlockedDraft = nil
                            try? SecureSession.clear()
                        }
                        throw APIError.denied
                    }
                }
            }
            guard let rotation=renewal else { throw APIError.denied }
            try await rotation.value
        }
        try Task.checkCancellation()
        guard generation == epoch,let access=current?.access else { throw APIError.denied }
        return access
    }
    func team(_ workspace:UUID,actor:UUID,target:UUID?=nil,role:String?=nil) async throws -> [TeamMember] {
        let token=try await access()
        guard try await approvalIdentity()==actor,current?.access==token else{throw APIError.denied}
        let url=try endpoint("ThinkFrameAPIOrigin",path:"/v1/workspaces/"+workspace.uuidString.lowercased()+"/members")
        if let target {
            guard target != actor else {throw APIError.denied}
            var changes:[String:Any]=["userId":target.uuidString.lowercased()]
            if let role {changes["role"]=role}
            let data=try await request(url,method:role == nil ? "DELETE":"PATCH",bearer:token,body:changes)
            guard current?.access==token,let reply=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{
                throw APIError.invalidResponse
            }
            if let role {
                guard let item=reply["member"] as? [String:Any],item["workspace_id"] as? String==workspace.uuidString.lowercased(),
                      item["user_id"] as? String==target.uuidString.lowercased(),item["role"] as? String==role else{
                    throw APIError.invalidResponse
                }
            } else if reply["ok"] as? Bool != true {throw APIError.invalidResponse}
        }
        struct Reply:Decodable {let members:[TeamMember]}
        let result=try JSONDecoder().decode(Reply.self,from:await request(url,bearer:token)).members
        guard current?.access==token,result.count<=1000,Set(result.map(\.user_id)).count==result.count,
              result.contains(where:{$0.user_id==actor && $0.status=="active"}) else{throw APIError.denied}
        return result
    }

    func workspaces() async throws -> [Membership] {
        let data = try await request(endpoint("ThinkFrameAPIOrigin", path: "/v1/workspaces"), bearer: access())
        let rows = try JSONDecoder().decode(WorkspaceReply.self, from: data).workspaces
        guard rows.count <= 1000, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ $0.status == "active" && ($0.workspaces == nil || $0.workspaces?.id == $0.id) }) else { throw APIError.invalidResponse }
        return rows
    }
    func auditActivity(workspace:UUID,actor:UUID,command:AuditCommand)async throws->NativeAuditPage {
        try command.validate(workspace:workspace)
        let bearer=try await access(),epoch=generation
        struct Identity:Decodable {let id:UUID}
        let identity=try JSONDecoder().decode(Identity.self,from:await request(endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/user"),bearer:bearer,key:publicKey()))
        guard identity.id==actor,generation==epoch else{throw APIError.denied}
        let membershipURL=try endpoint("ThinkFrameAPIOrigin",path:"/v1/workspaces")
        let before=try JSONDecoder().decode(WorkspaceReply.self,from:await request(membershipURL,bearer:bearer)).workspaces
        let scope=try auditAuthorizedScope(before,workspace:workspace,command:command)
        let path=command.scope=="organization" ? "/v1/organizations/"+(command.organization_id?.uuidString.lowercased() ?? "")+"/activity" : "/v1/workspaces/"+workspace.uuidString.lowercased()+"/activity"
        try Task.checkCancellation()
        let target=try endpoint("ThinkFrameAPIOrigin",path:path,query:command.query)
        guard var queryURL=URLComponents(url:target,resolvingAgainstBaseURL:false) else{throw APIError.configuration}
        // Preserve positive timezone offsets through form-style query parsing.
        queryURL.percentEncodedQuery=queryURL.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let activityURL=queryURL.url else{throw APIError.configuration}
        let data=try await request(activityURL,bearer:bearer)
        let page=try AuditPage.confirmed(data,scope:scope,command:command)
        let after=try JSONDecoder().decode(WorkspaceReply.self,from:await request(membershipURL,bearer:bearer)).workspaces
        guard generation==epoch,try auditAuthorizedScope(after,workspace:workspace,command:command)==scope else{throw APIError.denied}
        try Task.checkCancellation()
        return NativeAuditPage(schema:"thinkframe.native-audit-page.v1",actor_id:actor,workspace_id:workspace,
            organization_id:command.organization_id,command:command,scope_workspaces:scope,page:page)
    }
    func localChat(workspace: UUID, prompt: String) async throws -> ChatReply {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 4096 else { throw APIError.configuration }
        let data = try await request(endpoint("ThinkFrameAPIOrigin", path: "/v1/local/chat"), method: "POST",
                                     bearer: access(), body: ["workspace_id": workspace.uuidString.lowercased(),
                                     "messages": [["role": "user", "content": prompt]], "max_output_tokens": 256])
        let result = try JSONDecoder().decode(ChatReply.self, from: data)
        guard result.cost_status == "local_no_provider_charge", result.text.utf8.count <= 32768 else { throw APIError.invalidResponse }
        return result
    }
    private func localRunRequest(workspace: UUID, values: [String: Any]) async throws -> Data {
        var body = values
        body["workspace_id"] = workspace.uuidString.lowercased()
        return try await request(endpoint("ThinkFrameAPIOrigin", path: "/v1/local/runs"),
                                 method: "POST", bearer: access(), body: body)
    }
    func transferEvidence(workspace:UUID,rows:[GeminiRun],goal:String,id:UUID,preview:EvidencePreview?) async throws ->Data {
        guard (1...3).contains(rows.count), rows.allSatisfy({
            $0.workspace_id==workspace && $0.actor_id==rows.first?.actor_id && $0.answer_state=="available"
        }) else { throw APIError.invalidResponse }
        var values:[String:Any]=["operation":preview==nil ? "evidence_preview":"released_evidence",
            "id":id.uuidString.lowercased(),"sources":rows.map{$0.id.uuidString.lowercased()},
            "objective":goal,"consent":preview != nil]
        if let preview { values["digest"]=preview.digest }
        return try await localRunRequest(workspace:workspace,values:values)
    }

    func transferRetainedEvidence(workspace:UUID,group:RetainedGeminiObjective,ids:[UUID],goal:String,id:UUID,preview:EvidencePreview?) async throws ->Data {
        let eligible=Set(group.entries.filter{$0.answer_state=="available" && $0.receipt_id != nil}.map(\.id))
        guard group.workspace_id==workspace, (1...3).contains(ids.count),
              Set(ids).count==ids.count, Set(ids).isSubset(of:eligible) else {throw APIError.invalidResponse}
        var values:[String:Any]=["operation":preview==nil ? "evidence_preview":"released_evidence",
            "id":id.uuidString.lowercased(),"sources":ids.map{$0.uuidString.lowercased()},
            "recovery_root":group.root_id.uuidString.lowercased(),"objective":goal,"consent":preview != nil]
        if let preview { values["digest"]=preview.digest }
        return try await localRunRequest(workspace:workspace,values:values)
    }

    func localRuns(workspace: UUID) async throws -> [LocalRun] {
        let data = try await localRunRequest(workspace: workspace, values: ["operation":"list"])
        let values = try JSONDecoder().decode([LocalRun].self, from: data)
        guard values.count <= 10, Set(values.map(\.id)).count == values.count else { throw APIError.invalidResponse }
        for row in values { try row.validate(workspace: workspace) }
        return values
    }
    func submitLocalRun(workspace: UUID, id: UUID, prompt: String, mode: String, parent: UUID?, documents: Bool = false, memories: Bool = false, collection: String = "", policy: LocalPolicy? = nil, grant:LocalToolGrant? = nil, explicitPlan:LocalMixedPlan? = nil) async throws -> LocalRun {
        guard ["chat","team"].contains(mode), !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prompt.utf8.count <= (mode == "team" ? 2000 : 4000), mode == "chat" || parent == nil else { throw APIError.configuration }
        var body: [String: Any] = ["operation":"submit","id":id.uuidString.lowercased(),"mode":mode,"prompt":prompt,"max_output":256]
        body["use_documents"] = documents
        body["use_memories"] = memories
        if let policy {
            guard mode == "team", policy.valid else { throw APIError.configuration }
            body["policy"] = ["roles":policy.roles, "support_tokens":policy.support_tokens,
                              "parallelism":policy.parallelism] as [String:Any]
        }
        if let grant {
            guard grant.allowed(policy) else {throw APIError.configuration}
            body["grant"]=["agent":grant.agent,"tool":grant.tool]
        }
        if let explicitPlan {
            guard mode=="team", parent==nil, grant==nil, explicitPlan.valid(policy) else {throw APIError.configuration}
            body["explicit_plan"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(explicitPlan))
        }
        if documents && !collection.isEmpty {
            guard collection.count <= 80 else { throw APIError.configuration }
            body["collection"] = collection
        }
        if let parent { body["parent_id"] = parent.uuidString.lowercased() }
        let data = try await localRunRequest(workspace: workspace, values: body)
        let row = try JSONDecoder().decode(LocalRun.self, from: data)
        try row.validate(workspace: workspace)
        guard row.id == id, row.mode == mode, row.grant == grant, row.explicit_plan == explicitPlan, row.policy == policy, row.parent_id == parent, row.prompt == prompt,
              (documents || memories) == !(row.knowledge_refs ?? []).isEmpty,
              row.knowledge_refs?.allSatisfy({ $0.kind == "document" ? documents : memories }) ?? true else { throw APIError.invalidResponse }
        return row
    }
    func cancelLocalRun(workspace: UUID, id: UUID) async throws {
        let data = try await localRunRequest(workspace: workspace, values: ["operation":"cancel","id":id.uuidString.lowercased()])
        let status = try JSONDecoder().decode(CancelReply.self, from: data).status
        guard ["CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"].contains(status) else { throw APIError.invalidResponse }
    }
    func revokeLocalTool(workspace: UUID, run: LocalRun) async throws {
        guard run.canRevokeTool, try await approvalIdentity() == run.actor_id else { throw APIError.invalidResponse }
        let data = try await localRunRequest(workspace: workspace, values: ["operation":"revoke_tool","id":run.id.uuidString.lowercased(),"consent":true])
        let row = try JSONDecoder().decode(LocalRun.self, from:data)
        try row.validate(workspace:workspace)
        guard row.id == run.id, row.actor_id == run.actor_id, row.prompt == run.prompt, row.grant == run.grant, row.tool_revoked_at != nil else { throw APIError.invalidResponse }
    }
    func revokeLocalNodeTool(workspace:UUID,run:LocalRun,task:String) async throws {
        guard run.active, run.node_tool_activity?.contains(where:{$0.task_id==task && $0.canRevoke}) == true,
              try await approvalIdentity()==run.actor_id else {throw APIError.denied}
        let data=try await localRunRequest(workspace:workspace,values:["operation":"revoke_node_tool","id":run.id.uuidString.lowercased(),"task_id":task,"consent":true])
        let row=try JSONDecoder().decode(LocalRun.self,from:data)
        try row.validate(workspace:workspace)
        guard row.id==run.id, row.actor_id==run.actor_id, row.prompt==run.prompt, row.explicit_plan==run.explicit_plan,
              row.node_tool_activity?.contains(where:{$0.task_id==task && $0.state=="revoked"})==true,
              try await approvalIdentity()==run.actor_id else {throw APIError.invalidResponse}
    }
    func forgetLocalRun(workspace: UUID, id: UUID) async throws {
        let data = try await localRunRequest(workspace: workspace, values: ["operation":"forget","id":id.uuidString.lowercased()])
        guard try JSONDecoder().decode(ForgetReply.self, from: data).removed else { throw APIError.invalidResponse }
    }
    private func geminiConnectionRequest(workspace: UUID, method: String = "GET", body: [String: Any]? = nil, actor:UUID?=nil) async throws -> GeminiConnection {
        let path = "/v1/workspaces/" + workspace.uuidString.lowercased() + "/gemini-connection"
        let bearer=try await access(),epoch=generation
        if let actor {
            struct Identity:Decodable {let id:UUID}
            let identity=try JSONDecoder().decode(Identity.self,from:await request(endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/user"),bearer:bearer,key:publicKey()))
            guard identity.id==actor,generation==epoch else {throw APIError.denied}
        }
        try Task.checkCancellation()
        let result = try JSONDecoder().decode(GeminiConnection.self, from: await request(
            endpoint("ThinkFrameAPIOrigin", path: path), method: method, bearer: bearer, body: body))
        guard generation==epoch else {throw APIError.denied}
        try result.validate()
        return result
    }
    func geminiConnection(workspace: UUID) async throws -> GeminiConnection {
        try await geminiConnectionRequest(workspace: workspace)
    }
    func saveGeminiConnection(workspace: UUID, revision: Int, key: String, actor:UUID?=nil) async throws -> GeminiConnection {
        guard (0..<2147483647).contains(revision), (16...4096).contains(key.utf8.count),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw APIError.configuration }
        let result = try await geminiConnectionRequest(workspace: workspace, method: "PUT", body: ["revision":revision,"api_key":key],actor:actor)
        guard result.revision == revision + 1, result.state == "pending_verification" else { throw APIError.invalidResponse }
        return result
    }
    func disconnectGeminiConnection(workspace: UUID, revision: Int, actor:UUID?=nil) async throws -> GeminiConnection {
        let result = try await geminiConnectionRequest(workspace: workspace, method: "DELETE", body: ["revision":revision],actor:actor)
        guard result.state == "disconnected" else { throw APIError.invalidResponse }
        return result
    }
    func verifyGeminiConnection(workspace:UUID,revision:Int,actor:UUID?=nil) async throws -> GeminiConnection {
        guard (0...2147483647).contains(revision) else {throw APIError.configuration}
        let result=try await geminiConnectionRequest(workspace:workspace,method:"POST",body:["revision":revision],actor:actor)
        guard result.revision==revision else {throw APIError.invalidResponse}
        return result
    }
    private func geminiRequest(workspace: UUID, values: [String: Any]) async throws -> Data {
        var body = values
        body["workspace_id"] = workspace.uuidString.lowercased()
        return try await request(endpoint("ThinkFrameAPIOrigin", path: "/v1/gemini/chats"),
                                 method: "POST", bearer: access(), body: body)
    }
    struct CopyReceipt: Decodable, Sendable {
        struct Entry: Decodable, Identifiable, Sendable {
            let id: UUID
            let bytes: Int
            let created_at: String
        }
        let workspace_id, actor_id: UUID
        let id: UUID?
        let action: String
        let copies: [Entry]
        let enabled: Bool
        var ciphertext: Data?
    }

    func chatCopies(_ workspace:UUID, actor:UUID, action:String, id:UUID? = nil,
                    bytes:Data? = nil) async throws -> CopyReceipt {
        guard ["list","save","read","delete"].contains(action), (action == "list") == (id == nil),
              (action == "save") == (bytes != nil) else { throw APIError.denied }
        var body:[String:Any] = ["workspace_id":workspace.uuidString.lowercased(),
            "actor_id":actor.uuidString.lowercased(),"action":action,"confirm":action == "save" || action == "delete"]
        if let id { body["id"] = id.uuidString.lowercased() }
        if let bytes {
            guard (80...1048576).contains(bytes.count) else { throw APIError.denied }
            body["ciphertext"] = bytes.base64EncodedString()
        }
        try Task.checkCancellation()
        let data = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/chat/copies"),
                                     method:"POST",bearer:access(),body:body)
        let result = try JSONDecoder().decode(CopyReceipt.self,from:data)
        let item = result.copies.first(where:{ $0.id == id })
        guard result.actor_id == actor, result.workspace_id == workspace, result.action == action,
              result.id == id, result.copies.count <= 20, Set(result.copies.map(\.id)).count == result.copies.count,
              result.copies.allSatisfy({ (80...1048576).contains($0.bytes) }),
              (action == "read") == (result.ciphertext != nil),
              action != "read" || item?.bytes == result.ciphertext?.count,
              action != "save" || item?.bytes == bytes?.count,
              action != "delete" || item == nil else { throw APIError.invalidResponse }
        try Task.checkCancellation()
        return result
    }

    func searchIndex(workspace:UUID,query:String,archived:Bool) async throws -> [IndexEntry] {
        let data = try await geminiRequest(workspace:workspace,values:["operation":"browse","query":query,"archived":archived])
        let rows = try JSONDecoder().decode([IndexEntry].self,from:data)
        guard rows.count <= 100, Set(rows.map(\.id)).count == rows.count, Set(rows.map(\.actor_id)).count <= 1,
              rows.allSatisfy({ row in
                  row.workspace_id == workspace && row.archived == archived && row.turn_count > 0 &&
                  row.revision >= 0 && (row.title?.count ?? 0) <= 100 && row.preview.count <= 100 &&
                  row.conversation_stamp.range(of:"^[0-9a-f]{32}$",options:.regularExpression) != nil
              }) else { throw APIError.invalidResponse }
        return rows
    }

    func forgetConversation(workspace: UUID, row: IndexEntry) async throws {
        guard row.workspace_id == workspace, !row.objective, (2...100).contains(row.turn_count)
        else { throw APIError.invalidResponse }
        let data = try await geminiRequest(workspace: workspace, values: [
            "operation":"forget_thread", "id":row.id.uuidString.lowercased(),
            "turn_count":row.turn_count, "conversation_stamp":row.conversation_stamp, "consent":true
        ])
        guard try JSONDecoder().decode(ForgetReply.self, from:data).removed else { throw APIError.invalidResponse }
    }

    func updateIndex(workspace:UUID,row:IndexEntry,title:String,pin:Bool,archive:Bool,group:Bool) async throws {
        guard row.workspace_id == workspace, (0..<2147483647).contains(row.revision) else { throw APIError.invalidResponse }
        var values:[String:Any] = ["operation":"organize","id":row.id.uuidString.lowercased(),
                                   "title":title,"pinned":pin,"archived":archive,"revision":row.revision]
        if group { values["conversation_stamp"] = row.conversation_stamp }
        let data = try await geminiRequest(workspace:workspace,values:values)
        let result = try JSONDecoder().decode([IndexEntry].self,from:data)
        guard result.count == 1, let item = result.first, item.workspace_id == workspace, item.id == row.id,
              item.actor_id == row.actor_id, item.revision == row.revision+1, item.pinned == pin,
              item.archived == archive else { throw APIError.invalidResponse }
    }

    func alternatives(workspace: UUID, source: GeminiRun, priority:String) async throws -> [GeminiAlternative] {
        try source.validate(workspace: workspace)
        let data = try await geminiRequest(workspace: workspace, values: [
            "operation":"routes", "priority":priority, "source_id":source.id.uuidString.lowercased()])
        let list = try JSONDecoder().decode(GeminiOptions.self, from: data)
        guard list.priority == priority, list.workspace_id == workspace, list.actor_id == source.actor_id,
              list.source_id == source.id, list.prompt.utf8.elementsEqual(source.prompt.utf8),
              list.max_output == source.max_output, list.options.count <= 16,
              Set(list.options.map(\.model_id)).count == list.options.count,
              list.options.allSatisfy({ option in
                option.model_id != source.model_id && (1...999999).contains(option.input_bound) &&
                option.model_id.range(of: "^models/[a-zA-Z0-9._-]{1,193}$", options:.regularExpression) != nil &&
                option.digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil
              }) else { throw APIError.invalidResponse }
        return list.options
    }
    func authorizeAlternative(workspace: UUID, source: GeminiRun, option: GeminiAlternative, id: UUID) async throws {
        try source.validate(workspace: workspace)
        let data = try await geminiRequest(workspace:workspace, values:[
            "operation":"reroute", "source_id":source.id.uuidString.lowercased(),
            "id":id.uuidString.lowercased(), "model_id":option.model_id, "digest":option.digest, "consent":true])
        let run = try JSONDecoder().decode(GeminiRun.self, from:data)
        try run.validate(workspace:workspace)
        guard run.actor_id == source.actor_id, run.id == id, run.model_id == option.model_id,
              run.prompt.utf8.elementsEqual(source.prompt.utf8), run.max_output == source.max_output
        else { throw APIError.invalidResponse }
    }
    func compareGemini(workspace: UUID, ids:[UUID]) async throws -> [GeminiRun] {
        guard (2...4).contains(ids.count), Set(ids).count == ids.count else { throw APIError.invalidResponse }
        let data = try await geminiRequest(workspace:workspace, values:[
            "operation":"compare","ids":ids.map { $0.uuidString.lowercased() }])
        let runs = try JSONDecoder().decode([GeminiRun].self, from:data)
        for run in runs { try run.validate(workspace:workspace) }
        guard runs.map(\.id) == ids, Set(runs.map(\.actor_id)).count == 1,
              runs.allSatisfy({ $0.answer_state == "available" }) else { throw APIError.invalidResponse }
        return runs
    }
    func geminiRuns(workspace: UUID, thread: UUID? = nil, offset: Int = 0) async throws -> [GeminiRun] {
        var command: [String:Any] = ["operation":"list"]
        if let thread { command = ["operation":"thread","source_id":thread.uuidString.lowercased(),"offset":offset] }
        let result = try JSONDecoder().decode([GeminiRun].self, from: await geminiRequest(workspace: workspace, values: command))
        guard result.count <= 10, Set(result.map(\.id)).count == result.count else { throw APIError.invalidResponse }
        for row in result { try row.validate(workspace: workspace) }
        return result
    }
    func readGeminiRun(workspace: UUID, id: UUID) async throws -> GeminiRun {
        let row = try JSONDecoder().decode(GeminiRun.self, from: await geminiRequest(workspace: workspace, values: ["operation":"read","id":id.uuidString.lowercased()]))
        try row.validate(workspace: workspace)
        guard row.id == id else { throw APIError.invalidResponse }
        return row
    }
    func objective(workspace: UUID, root: UUID, approvedDigest: String? = nil, stop: Bool = false) async throws -> GeminiObjective {
        var values: [String: Any] = ["operation":stop ? "objective_stop" : "objective_read", "root_id":root.uuidString.lowercased()]
        if let approvedDigest {
            values["operation"] = "objective_advance"
            values["digest"] = approvedDigest
            values["consent"] = true
        }
        let view = try JSONDecoder().decode(GeminiObjective.self, from: await geminiRequest(workspace:workspace, values:values))
        try view.validate(workspace:workspace, root:root)
        return view
    }

    func approveSiblings(workspace: UUID, root: UUID, pair: GeminiObjective.Siblings) async throws -> GeminiObjective {
        let actor=try await approvalIdentity()
        guard pair.children.count==2 else {throw APIError.invalidResponse}
        let children: [[String:Any]] = try pair.children.map {child in
            guard let id=child.id else {throw APIError.invalidResponse}
            return ["id":id.uuidString.lowercased(),"digest":child.digest,"consent":true]
        }
        let raw=try await geminiRequest(workspace:workspace,values:["operation":"objective_siblings","root_id":root.uuidString.lowercased(),"revision":pair.revision,"children":children])
        let view=try JSONDecoder().decode(GeminiObjective.self,from:raw)
        try view.validate(workspace:workspace,root:root)
        guard view.actor_id==actor else {throw APIError.invalidResponse}
        return view
    }

    func hostedEffectCapacity(workspace: UUID) async throws -> HostedEffectCapacity {
        let actor = try await approvalIdentity()
        let raw = try await geminiRequest(workspace: workspace, values:["operation":"hosted_capacity"])
        let view = try JSONDecoder().decode(HostedEffectCapacity.self, from:raw)
        guard view.workspace_id == workspace, view.actor_id == actor, view.one_in_flight,
              view.revision >= 0, view.own_claimed >= 0, view.own_uncertain >= 0,
              ["inactive","expired","missing","blocked","configured"].contains(view.scope_status),
              view.enforced == (view.policy_valid_until != nil),
              view.enforced == (view.scope_status != "inactive") else { throw APIError.invalidResponse }
        return view
    }

    func retainedObjective(workspace: UUID, root: UUID) async throws -> RetainedGeminiObjective {
        let actor = try await approvalIdentity()
        let raw = try await geminiRequest(workspace:workspace,values:["operation":"objective_recovery","root_id":root.uuidString.lowercased()])
        let view = try JSONDecoder().decode(RetainedGeminiObjective.self,from:raw)
        try view.validate(workspace:workspace,root:root,actor:actor)
        return view
    }

    func forgetRetainedObjective(workspace: UUID, view: RetainedGeminiObjective) async throws {
        let actor = try await approvalIdentity()
        try view.validate(workspace:workspace,root:view.root_id,actor:actor)
        guard view.deletable else { throw APIError.invalidResponse }
        let raw = try await geminiRequest(workspace:workspace,values:["operation":"objective_forget",
            "root_id":view.root_id.uuidString.lowercased(),"ids":view.entries.map{$0.id.uuidString.lowercased()},"consent":true])
        struct Removed: Decodable { let removed: Bool }
        guard try JSONDecoder().decode(Removed.self,from:raw).removed else { throw APIError.invalidResponse }
    }

    func recoveryRun(workspace: UUID, objective: GeminiObjective) async throws -> LocalRun {
        guard let job = objective.local_job, objective.workspace_id == workspace else { throw APIError.invalidResponse }
        let data = try await localRunRequest(workspace:workspace, values:["operation":"read","id":job.uuidString.lowercased()])
        let row = try JSONDecoder().decode(LocalRun.self, from:data)
        try row.validate(workspace:workspace)
        guard row.id == job, row.actor_id == objective.actor_id, row.mode == "chat", row.parent_id == nil,
              row.prompt.utf8.elementsEqual(objective.task.utf8) else { throw APIError.invalidResponse }
        return row
    }

    func privatePreview(workspace:UUID,id:UUID,values:[String:Any]) async throws -> PrivatePreview {
        let actor=try await approvalIdentity()
        let data=try await geminiRequest(workspace:workspace,values:values)
        let row=try JSONDecoder().decode(PrivatePreview.self,from:data)
        guard row.workspace_id==workspace, row.actor_id==actor, row.id==id,
              row.mode==(values["mode"] as? String), (1...4000).contains(row.prompt.utf8.count),
              (1...512).contains(row.max_output), row.documents.count<=4,row.memory_ids.count<=2,
              row.documents.count+row.memory_ids.count>0,
              row.model_id.range(of:"^models/[a-zA-Z0-9._-]{1,193}$",options:.regularExpression) != nil,
              row.digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil
        else { throw APIError.invalidResponse }
        return row
    }

    func confirmContext(workspace:UUID,values:[String:Any],preview:PrivatePreview) async throws {
        guard try await approvalIdentity()==preview.actor_id, workspace==preview.workspace_id
            else { throw APIError.denied }
        let data=try await geminiRequest(workspace:workspace,values:values)
        let row=try JSONDecoder().decode(GeminiRun.self,from:data)
        try row.validate(workspace:workspace)
        guard row.actor_id==preview.actor_id,row.id==preview.id,row.model_id==preview.model_id,
              row.max_output==preview.max_output,row.prompt.utf8.elementsEqual(preview.prompt.utf8)
            else { throw APIError.invalidResponse }
    }

    func previewChatTurn(workspace:UUID, source:UUID, action:String, prompt:String) async throws -> ReviewedChatTurn {
        let id=UUID()
        let actor=try await approvalIdentity()
        var values:[String:Any]=["operation":"turn_preview","action":action,
            "source_id":source.uuidString.lowercased(),"id":id.uuidString.lowercased()]
        if action != "regenerate" { values["prompt"]=prompt; values["max_output"]=256 }
        let data=try await geminiRequest(workspace:workspace,values:values)
        let view=try JSONDecoder().decode(ReviewedChatTurn.self,from:data)
        guard view.actor_id==actor,view.workspace_id==workspace,view.id==id,view.source_id==source,
              view.action==action,(1...512).contains(view.max_output),(1...4000).contains(view.prompt.utf8.count),
              action=="continue" || view.prompt.utf8.elementsEqual(prompt.utf8),
              view.destination=="https://generativelanguage.googleapis.com/v1beta/"+view.model_id+":streamGenerateContent?alt=sse",
              view.decision.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else {throw APIError.invalidResponse}
        return view
    }

    func submitGeminiRun(workspace: UUID, id: UUID, prompt: String, consent: Bool, source: UUID? = nil, action: String = "continue", recovery: Bool = false, aggregateInput:Int?=nil,aggregateTotal:Int?=nil,review:ReviewedChatTurn?=nil) async throws -> GeminiRun {
        guard !recovery || (source == nil && prompt.utf8.count <= 1200) else { throw APIError.configuration }
        guard (aggregateInput == nil && aggregateTotal == nil) || (source == nil && prompt.utf8.count<=2400 &&
            (aggregateInput.map{(1...3999996).contains($0)} ?? true) && (aggregateTotal.map{(2...4001280).contains($0)} ?? true)) else {throw APIError.configuration}
        guard consent, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...4000).contains(prompt.utf8.count) else { throw APIError.configuration }
        if let source {
            guard ["edit","continue","regenerate"].contains(action),
                  action != "continue" || prompt.utf8.count <= 2000 else { throw APIError.configuration }
            let actor=try await approvalIdentity()
            guard let review,review.id==id,review.source_id==source,review.actor_id==actor,
                  review.workspace_id==workspace,review.action==action else {throw APIError.configuration}
            var command: [String:Any] = ["operation":"turn_submit","action":action,"decision":review.decision,"source_id":source.uuidString.lowercased(),
                "id":id.uuidString.lowercased(),"consent":true]
            if action != "regenerate" { command["prompt"] = prompt; command["max_output"] = 256 }
            let row = try JSONDecoder().decode(GeminiRun.self, from: await geminiRequest(workspace:workspace, values:command))
            try row.validate(workspace:workspace)
            guard row.id==id,row.actor_id==actor,row.prompt.utf8.elementsEqual(review.prompt.utf8),
                  row.model_id==review.model_id,row.max_output==review.max_output else { throw APIError.invalidResponse }
            return row
        }
        if prompt.utf8.count <= 2400 {
            var values:[String:Any]=["operation":"objective_start","allow_local_recovery":recovery,"id":id.uuidString.lowercased(),"task":prompt,"max_output":256,"consent":true]
            if let aggregateInput {values["aggregate_input_limit"]=aggregateInput}
            if let aggregateTotal {values["aggregate_total_limit"]=aggregateTotal}
            let view = try JSONDecoder().decode(GeminiObjective.self, from: await geminiRequest(workspace:workspace,values:values))
            try view.validate(workspace:workspace, root:id)
            guard view.task == prompt, let row = view.steps.first?.run,
                let manifest=try JSONSerialization.jsonObject(with:Data(row.prompt.utf8)) as? [String:Any],
                (manifest["aggregate_input_limit"] as? Int) == aggregateInput,
                (manifest["aggregate_total_limit"] as? Int) == aggregateTotal else { throw APIError.invalidResponse }
            return row
        }
        let row = try JSONDecoder().decode(GeminiRun.self, from: await geminiRequest(workspace: workspace,
            values: ["operation":"submit","id":id.uuidString.lowercased(),"prompt":prompt,"max_output":256,"consent":true]))
        try row.validate(workspace: workspace)
        guard row.id == id, row.prompt == prompt, row.max_output == 256 else { throw APIError.invalidResponse }
        return row
    }
    func cancelGeminiRun(workspace: UUID, id: UUID) async throws {
        let value = try JSONDecoder().decode(CancelReply.self, from: await geminiRequest(workspace: workspace,
            values: ["operation":"cancel","id":id.uuidString.lowercased()]))
        guard ["CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"].contains(value.status) else { throw APIError.invalidResponse }
    }
    func forgetGeminiRun(workspace: UUID, id: UUID) async throws {
        let value = try JSONDecoder().decode(ForgetReply.self, from: await geminiRequest(workspace: workspace,
            values: ["operation":"forget","id":id.uuidString.lowercased()]))
        guard value.removed else { throw APIError.invalidResponse }
    }
    // This consumes the existing caller-bound snapshot stream. No token,
    // prompt, event payload or native credential is written to disk or logs.
    private func runEvents(path: String, workspace: UUID,
                           snapshot: (Data) async throws -> Bool) async throws {
        let url = try endpoint("ThinkFrameAPIOrigin", path: path,
                               query: [URLQueryItem(name: "workspace_id", value: workspace.uuidString.lowercased())])
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
        req.setValue("Bearer " + (try await access()), forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (bytes, response) = try await http.bytes(for: req)
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if response.statusCode == 401 || response.statusCode == 403 { throw APIError.denied }
        guard response.statusCode == 200,
              response.mimeType?.lowercased() == "text/event-stream",
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw APIError.unavailable }
        var line = Data()
        var data: Data?
        var event: String?
        var total = 0
        var count = 0
        var seen = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(35))
        for try await byte in bytes {
            try Task.checkCancellation()
            total += 1
            guard total <= 4*1024*1024, ContinuousClock.now < deadline else { throw APIError.unavailable }
            if byte != 10 {
                guard line.count < 256*1024 else { throw APIError.invalidResponse }
                line.append(byte)
                continue
            }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty {
                if let payload = data {
                    count += 1
                    guard count <= 64 else { throw APIError.invalidResponse }
                    switch event {
                    case nil:
                        seen = true
                        if try await snapshot(checkedJSON(payload)) { return }
                    case "reconnect":
                        guard seen, payload == Data("{}".utf8) else { throw APIError.invalidResponse }
                        return
                    case "unavailable":
                        throw APIError.denied
                    default: throw APIError.invalidResponse
                    }
                } else if event != nil { throw APIError.invalidResponse }
                data = nil; event = nil
            } else if line.starts(with: Data("data: ".utf8)) {
                guard data == nil else { throw APIError.invalidResponse }
                data = Data(line.dropFirst(6))
            } else if line.starts(with: Data("event: ".utf8)) {
                guard event == nil, let name = String(data: line.dropFirst(7), encoding: .utf8),
                      ["reconnect","unavailable"].contains(name) else { throw APIError.invalidResponse }
                event = name
            } else if line != Data(": heartbeat".utf8) { throw APIError.invalidResponse }
            line.removeAll(keepingCapacity: true)
        }
        guard seen, line.isEmpty, data == nil, event == nil else { throw APIError.unavailable }
    }

    func watchLocalRun(workspace: UUID, run: LocalRun,
                       onSnapshot: @MainActor @Sendable (LocalRun) -> Void) async throws {
        try await runEvents(path: "/v1/local/runs/" + run.id.uuidString.lowercased() + "/events", workspace: workspace) { payload in
            let row = try JSONDecoder().decode(LocalRun.self, from: payload)
            try row.validate(workspace: workspace)
            guard row.id == run.id, row.actor_id == run.actor_id, row.prompt == run.prompt,
                  row.mode == run.mode, row.parent_id == run.parent_id else { throw APIError.invalidResponse }
            try Task.checkCancellation()
            await onSnapshot(row)
            return !row.active
        }
    }
    func watchGeminiRun(workspace: UUID, run: GeminiRun,
                        onSnapshot: @MainActor @Sendable (GeminiRun) -> Void) async throws {
        try await runEvents(path: "/v1/gemini/chats/" + run.id.uuidString.lowercased() + "/events", workspace: workspace) { payload in
            let row = try JSONDecoder().decode(GeminiRun.self, from: payload)
            try row.validate(workspace: workspace)
            guard row.id == run.id, row.actor_id == run.actor_id, row.prompt == run.prompt,
                  row.model_id == run.model_id, row.max_output == run.max_output else { throw APIError.invalidResponse }
            try Task.checkCancellation()
            await onSnapshot(row)
            return !row.active && row.answer_state != "accounting_pending"
        }
    }
    func streamLocalChat(workspace: UUID, requestID: UUID, prompt: String,
                         onText: @MainActor @Sendable (String) -> Void) async throws -> LocalCompletion {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prompt.utf8.count <= 4096 else { throw APIError.configuration }
        let bearer = try await access()
        var req = URLRequest(url: try endpoint("ThinkFrameAPIOrigin",path:"/v1/local/chat-stream"),
                             cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:75)
        req.httpMethod = "POST"
        req.setValue("Bearer "+bearer,forHTTPHeaderField:"Authorization")
        req.setValue("text/event-stream",forHTTPHeaderField:"Accept")
        req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject:[
            "workspace_id":workspace.uuidString.lowercased(),"request_id":requestID.uuidString.lowercased(),
            "messages":[["role":"user","content":prompt]],"max_output_tokens":256])
        let (bytes,response) = try await http.bytes(for:req)
        guard let response = response as? HTTPURLResponse,response.statusCode == 200,
              response.mimeType?.lowercased() == "text/event-stream",
              (response.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw APIError.unavailable }
        struct Delta: Decodable {
            let workspace_id: UUID; let request_id: UUID; let sequence: Int; let text: String
        }
        struct Complete: Decodable {
            let workspace_id: UUID; let request_id: UUID; let sequence: Int; let result: LocalCompletion
        }
        var line=Data()
        var event:String?
        var data:Data?
        var output=""
        var outputBytes=0
        var sequence=0
        var total=0
        let deadline=ContinuousClock.now.advanced(by:.seconds(78))
        let decoder=JSONDecoder()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard current?.access == bearer else { throw APIError.denied }
            total+=1
            guard total<=1024*1024,ContinuousClock.now<deadline else { throw APIError.unavailable }
            if byte != 10 {
                guard line.count<256*1024 else { throw APIError.invalidResponse }
                line.append(byte);continue
            }
            if line.last==13 {line.removeLast()}
            if line.isEmpty {
                guard let raw=data,let name=event else {throw APIError.invalidResponse}
                let payload = try checkedJSON(raw)
                sequence+=1
                guard sequence<=2049 else {throw APIError.invalidResponse}
                if name=="delta" {
                    let value=try decoder.decode(Delta.self,from:payload)
                    guard value.workspace_id==workspace,value.request_id==requestID,value.sequence==sequence,
                          !value.text.isEmpty else {throw APIError.invalidResponse}
                    outputBytes+=value.text.utf8.count
                    guard outputBytes<=32768 else {throw APIError.invalidResponse}
                    output+=value.text
                    try Task.checkCancellation()
                    await onText(output)
                }else if name=="complete" {
                    let value=try decoder.decode(Complete.self,from:payload)
                    let result=value.result
                    guard value.workspace_id==workspace,value.request_id==requestID,value.sequence==sequence,
                          result.model=="thinkframe-local",result.cost_status=="local_no_provider_charge",
                          ["stop","length"].contains(result.finish_reason),
                          result.text==output,!output.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                          (1...256).contains(result.completion_tokens),(1...4096).contains(result.prompt_tokens),
                          result.prompt_tokens+result.completion_tokens<=4096
                    else {throw APIError.invalidResponse}
                    try Task.checkCancellation()
                    return result
                }else {throw APIError.unavailable}
                data=nil;event=nil
            }else if line.starts(with:Data("event: ".utf8)) {
                guard event==nil,let value=String(data:line.dropFirst(7),encoding:.utf8),
                      ["delta","complete","unavailable"].contains(value) else {throw APIError.invalidResponse}
                event=value
            }else if line.starts(with:Data("data: ".utf8)) {
                guard data==nil else {throw APIError.invalidResponse}
                data=Data(line.dropFirst(6))
            }else {throw APIError.invalidResponse}
            line.removeAll(keepingCapacity:true)
        }
        throw APIError.unavailable
    }

    func knowledge<T: Decodable>(_ type:T.Type, workspace:UUID, operation:String,
                                 fields:[String:Any] = [:]) async throws -> T {
        var body = fields
        body["workspace_id"] = workspace.uuidString.lowercased()
        body["operation"] = operation
        let data = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/knowledge"),method:"POST",
                                     bearer:access(),body:body)
        let result = try JSONDecoder().decode(KnowledgeReply<T>.self,from:data)
        guard result.operation == operation else { throw APIError.invalidResponse }
        return result.data
    }

    private func documentBytes(_ url:URL) throws -> Data {
        guard url.startAccessingSecurityScopedResource() else {throw APIError.denied}
        defer {url.stopAccessingSecurityScopedResource()}
        let file=try FileHandle(forReadingFrom:url)
        defer {try? file.close()}
        var bytes=Data()
        while bytes.count<=32768 {
            guard let chunk=try file.read(upToCount:32769-bytes.count),!chunk.isEmpty else {break}
            bytes.append(chunk)
        }
        guard (1...32768).contains(bytes.count) else {throw APIError.configuration}
        return bytes
    }

    func knowledgeDraft(workspace:UUID,file url:URL,includeImages:Bool) async throws -> (text:String,media:String) {
        let kind=url.pathExtension.lowercased()
        if let media=knowledgeTextTypes[kind] {
            let bytes=try documentBytes(url)
            guard var text=String(data:bytes,encoding:.utf8) else {throw APIError.invalidResponse}
            if text.hasPrefix("\u{feff}") {text.removeFirst()}
            guard !text.contains("\0"), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                else {throw APIError.invalidResponse}
            return (text,media)
        }
        let text=try await documentPreview(workspace:workspace,file:url,includeImages:includeImages)
        return (text,"text/plain")
    }

    func tableDraft(workspace: UUID, file url: URL, workbook: Bool) async throws -> String {
        guard url.pathExtension.lowercased() == (workbook ? "xlsx" : "csv") else { throw APIError.configuration }
        let bytes = try documentBytes(url)
        var value: String
        if workbook {
            value = try await documentPreview(workspace: workspace, kind: "xlsx_csv", bytes: bytes)
        } else {
            guard bytes.count <= 16384, let text = String(data: bytes, encoding: .utf8) else { throw APIError.configuration }
            value = text
            if value.hasPrefix("\u{feff}") { value.removeFirst() }
        }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.contains("\0"), value.utf8.count <= 16384 else { throw APIError.invalidResponse }
        return value
    }

    func documentPreview(workspace:UUID,file url:URL,includeImages:Bool=false) async throws -> String {
        let kind=url.pathExtension.lowercased()
        let bytes=try documentBytes(url)
        return try await documentPreview(workspace:workspace,kind:kind,bytes:bytes,
            includeImages:includeImages && ["docx","odt","pptx"].contains(kind))
    }

    func documentPreview(workspace: UUID, kind: String, bytes: Data, includeImages:Bool=false) async throws -> String {
        struct TextPreview: Decodable { let operation, data: String }
        guard previewExtensions.contains(kind) || (kind == "xlsx_csv" && !includeImages), (1...32768).contains(bytes.count)
        else { throw APIError.configuration }
        let response = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/knowledge"),method:"POST",
            bearer:access(),body:["operation":"office_preview","include_images":includeImages,"kind":kind,"content":bytes.base64EncodedString(),
                                  "workspace_id":workspace.uuidString.lowercased()])
        let preview = try JSONDecoder().decode(TextPreview.self,from:response)
        guard preview.operation == "office_preview", (1...32768).contains(preview.data.utf8.count),
              !preview.data.contains("\0") else { throw APIError.invalidResponse }
        return preview.data
    }

    func groupCsv(workspace: UUID, csv: String, by: String, measure: String, rows: Int) async throws -> [GroupedCSV.Group] {
        guard (1...16384).contains(csv.utf8.count), (1...250).contains(rows),
              [by,measure].allSatisfy({(1...40).contains($0.utf8.count)}) else { throw APIError.configuration }
        let data = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/library"),method:"POST",
            bearer:access(),body:["workspace_id":workspace.uuidString.lowercased(),"operation":"group_csv",
                                  "csv":csv,"group_by":by,"measure":measure])
        let result = try JSONDecoder().decode(GroupedCSV.self,from:data)
        guard result.rows==rows, result.group_by.utf8.elementsEqual(by.utf8),
              result.measure.utf8.elementsEqual(measure.utf8), result.valid else { throw APIError.invalidResponse }
        return result.groups
    }

    func profileCsv(workspace: UUID, csv: String) async throws -> StudioReply.Profile {
        guard (1...16384).contains(csv.utf8.count), !csv.contains("\0") else { throw APIError.configuration }
        let data = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/library"),method:"POST",
            bearer:access(),body:["workspace_id":workspace.uuidString.lowercased(),"operation":"profile_csv","csv":csv])
        let result = try JSONDecoder().decode(StudioReply.Profile.self,from:data)
        guard result.valid else { throw APIError.invalidResponse }
        return result
    }

    func studio(workspace: UUID, task:String, prompt:String, documents:Bool, csv:String, doi:String="", useDataCite:Bool=false) async throws -> StudioReply {
        let tool=useDataCite ? "datacite_record" : "crossref_work"
        var body:[String:Any] = ["workspace_id":workspace.uuidString.lowercased(),"task":task,"mode":"chat",
            "messages":[["role":"user","content":prompt]],"max_output_tokens":512,"use_documents":documents]
        if task == "data" {
            guard !documents, !csv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  csv.utf8.count <= 16384 else { throw APIError.configuration }
            body["data_csv"] = csv
        }
        if !doi.isEmpty {
            guard task=="research",!documents else { throw APIError.denied }
            body["grant"]=["agent":"answer","tool":tool,"doi":doi,"consent":true] as [String:Any]
        }
        let data = try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/local/context-chat"),method:"POST",
                                     bearer:access(),body:body)
        let response = try JSONDecoder().decode(StudioReply.self,from:data)
        if !doi.isEmpty {
            guard let activity=response.tool_activity,activity.agent=="answer",activity.tool==tool,
                  activity.data.doi==doi else { throw APIError.invalidResponse }
        } else if response.tool_activity != nil { throw APIError.invalidResponse }
        guard response.result.cost_status == "local_no_provider_charge", response.result.text.utf8.count<=12000,
              response.documents.count<=4, documents || response.documents.isEmpty,
              (task=="data") == (response.data_profile != nil), response.data_profile?.valid != false,
              response.memory_ids.isEmpty
        else { throw APIError.invalidResponse }
        return response
    }

    func mediaObject(_ workspace:UUID,_ actor:UUID,_ row:PrivateMedia,_ action:String,_ upload:Data?) async throws -> Data {
        let epoch=generation
        guard row.valid(workspace,actor),let mime=PrivateMedia.types[row.suffix],try await approvalIdentity()==actor,epoch==generation
            else{throw APIError.denied}
        let base="/storage/v1/object/"
        let object="thinkframe-media/"+row.path
        let bearer=try await access()
        guard epoch==generation else{throw APIError.denied}
        if action=="delete"{
            let data=try await request(endpoint("ThinkFrameSupabaseOrigin",path:base+"thinkframe-media"),
                method:"DELETE",bearer:bearer,key:publicKey(),body:["prefixes":[row.path]])
            guard let removed=try JSONSerialization.jsonObject(with:data) as? [[String:Any]],removed.count==1,
                  removed[0]["name"] as? String == row.path,epoch==generation
                else{throw APIError.invalidResponse}
            return Data()
        }
        let reading=action=="download"
        var req=URLRequest(url:try endpoint("ThinkFrameSupabaseOrigin",path:base+(reading ? "authenticated/":"")+object))
        req.setValue("Bearer "+bearer,forHTTPHeaderField:"Authorization")
        req.setValue(try publicKey(),forHTTPHeaderField:"apikey")
        req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        if !reading{
            guard action=="upload",let upload,(1...33554432).contains(upload.count) else{throw APIError.invalidResponse}
            req.httpMethod="POST";req.httpBody=upload
            req.setValue(mime,forHTTPHeaderField:"Content-Type")
            req.setValue("false",forHTTPHeaderField:"x-upsert")
            req.setValue("max-age=0",forHTTPHeaderField:"Cache-Control")
        }
        let (bytes,response)=try await http.bytes(for:req)
        guard let httpResponse=response as? HTTPURLResponse,(200...299).contains(httpResponse.statusCode),
              httpResponse.value(forHTTPHeaderField:"Content-Range")==nil,
              (httpResponse.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased()=="identity",
              reading ? (httpResponse.statusCode==200 && response.mimeType==mime) : response.mimeType=="application/json" else{throw APIError.unavailable}
        var data=Data()
        for try await byte in bytes{
            guard data.count<(reading ? 33554432:8192) else{throw APIError.invalidResponse}
            data.append(byte)
        }
        guard !data.isEmpty,epoch==generation,
              response.expectedContentLength<0 || response.expectedContentLength==Int64(data.count)
              else{throw APIError.invalidResponse}
        if !reading {
            guard let receipt=try JSONSerialization.jsonObject(with:checkedJSON(data)) as? [String:Any],
                  receipt["Key"] as? String == object else{throw APIError.invalidResponse}
        }
        return data
    }

    func templateCommand(_ workspace:UUID,_ actor:UUID,_ kind:String,_ values:[String:Any]) async throws -> Data {
        let bearer=try await access(),epoch=generation
        struct Identity:Decodable {let id:UUID}
        let identity=try JSONDecoder().decode(Identity.self,from:await request(endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/user"),bearer:bearer,key:publicKey()))
        guard identity.id==actor,generation==epoch else {throw APIError.denied}
        guard let route=["billing":"/v1/billing","entitlements":"/v1/entitlements","routes":"/v1/intelligence/routes","objectives":"/v1/intelligence/objectives","workerAvailability":"/v1/aai/availability","deliverables":"/v1/aai/deliverables","modelHistory":"/v1/autonomous/model-history","modelReleases":"/v1/autonomous/model-releases","modelDispatch":"/v1/autonomous/model-dispatch","modelTransition":"/v1/autonomous/model-transition","modelPrepare":"/v1/autonomous/model-prepare","modelRoute":"/v1/autonomous/model-route","localRoutes":"/v1/local/routes","hostedRoutes":"/v1/gemini/routes","library":"/v1/library","agent":"/v1/local/runs","workflow":"/v1/workflows","schedules":"/v1/workflow-schedules",
                         "orcid":"/v1/orcid-profile","github":"/v1/github-profile","connectors":"/v1/connectors","training":"/v1/training","knowledgeLifecycle":"/v1/knowledge-lifecycle","limits":"/v1/execution-policy","statements":"/v1/workspace-statement"][kind]
            else { throw APIError.configuration }
        if ["github","orcid"].contains(kind) {
            let allowed=kind=="github" ? ["status","repositories","sync","enable_sync","disable_sync","disconnect"] : ["status","works","disconnect"]
            guard let operation=values["operation"] as? String,allowed.contains(operation) else {throw APIError.denied}
        }
        var body=values
        body["workspace_id"]=workspace.uuidString.lowercased()
        try Task.checkCancellation()
        let result=try await request(endpoint("ThinkFrameAPIOrigin",path:route),method:"POST",bearer:bearer,body:body)
        guard generation==epoch else {throw APIError.denied}
        return result
    }

    func artifactRequest(workspace: UUID, actor: UUID, values: [String:Any]) async throws -> Data {
        let epoch=generation
        let bearer=try await access()
        guard generation==epoch else {throw APIError.denied}
        struct Identity:Decodable {let id:UUID}
        let identity=try JSONDecoder().decode(Identity.self,from:await request(
            endpoint("ThinkFrameSupabaseOrigin",path:"/auth/v1/user"),bearer:bearer,key:publicKey()))
        try Task.checkCancellation()
        guard identity.id==actor,generation==epoch,current?.access==bearer else {throw APIError.denied}
        var body = values
        body["kind"] = "artifact"
        body["workspace_id"] = workspace.uuidString.lowercased()
        let result=try await request(endpoint("ThinkFrameAPIOrigin",path:"/v1/library"),
                                     method:"POST",bearer:bearer,body:body)
        try Task.checkCancellation()
        guard generation==epoch,current?.access==bearer else {throw APIError.denied}
        return result
    }

    private func approvalRequest(workspace: UUID, values: [String: Any]) async throws -> Data {
        var body = values
        body["workspace_id"] = workspace.uuidString.lowercased()
        return try await request(endpoint("ThinkFrameAPIOrigin", path: "/v1/approvals"),
                                 method: "POST", bearer: access(), body: body)
    }
    func approvalIdentity() async throws -> UUID {
        struct Identity: Decodable { let id: UUID }
        return try JSONDecoder().decode(Identity.self, from: await request(
            endpoint("ThinkFrameSupabaseOrigin", path: "/auth/v1/user"), bearer: access(), key: publicKey())).id
    }
    func approvals(workspace: UUID) async throws -> [ShareApproval] {
        let rows = try JSONDecoder().decode([ShareApproval].self, from: await approvalRequest(workspace: workspace, values: ["operation":"list"]))
        guard rows.count <= 50, Set(rows.map(\.id)).count == rows.count else { throw APIError.invalidResponse }
        for row in rows { try row.validate(workspace: workspace) }
        return rows
    }
    func requestShare(workspace: UUID, id: UUID, document: UUID, actor: UUID) async throws -> ShareApproval {
        let row = try JSONDecoder().decode(ShareApproval.self, from: await approvalRequest(workspace: workspace, values: [
            "operation":"request","id":id.uuidString.lowercased(),"document_id":document.uuidString.lowercased()]))
        try row.validate(workspace: workspace)
        guard row.id == id, row.document_id == document, row.requester_id == actor else { throw APIError.invalidResponse }
        return row
    }
    func changeShare(workspace: UUID, item: ShareApproval, action: String, actor: UUID) async throws -> ShareApproval {
        try item.validate(workspace: workspace)
        guard ["approve","reject","revoke","execute"].contains(action) else { throw APIError.configuration }
        let row = try JSONDecoder().decode(ShareApproval.self, from: await approvalRequest(workspace: workspace, values: [
            "operation":action,"id":item.id.uuidString.lowercased(),"content_digest":item.content_digest]))
        try row.validate(workspace: workspace)
        guard row.id == item.id, row.content_digest == item.content_digest, row.document_id == item.document_id,
            row.requester_id == item.requester_id,
            (["approve","reject"].contains(action) ? row.reviewer_id == actor && row.requester_id != actor : row.requester_id == actor)
        else { throw APIError.invalidResponse }
        return row
    }
    func unlockDraft(workspace: UUID) async throws -> String? {
        unlockedDraft = nil
        let bearer = try await access()
        struct Identity: Decodable { let id: UUID }
        let identityURL = try endpoint("ThinkFrameSupabaseOrigin", path: "/auth/v1/user")
        let apiURL = try endpoint("ThinkFrameAPIOrigin", path: "/v1/workspaces")
        let identity = try JSONDecoder().decode(Identity.self, from: await request(identityURL, bearer: bearer, key: publicKey()))
        let members = try JSONDecoder().decode(WorkspaceReply.self, from: await request(apiURL,bearer: bearer)).workspaces
        guard current?.access == bearer, members.count <= 1000,
              Set(members.map(\.id)).count == members.count,
              let membership = members.first(where: { $0.id == workspace && $0.status == "active" }),
              ["owner","admin","manager","member"].contains(membership.role),
              membership.workspaces == nil || membership.workspaces?.id == workspace else { throw APIError.denied }
        let scope = DraftScope(actor: identity.id, workspace: workspace, apiOrigin: apiURL.absoluteString, identityOrigin: identityURL.absoluteString)
        let draft = try DeviceDraftStore.load(scope: scope)
        unlockedDraft = scope
        return draft
    }
    func saveDraft(workspace: UUID,text: String) throws {
        guard current != nil, let scope = unlockedDraft, scope.workspace == workspace else { throw APIError.denied }
        try DeviceDraftStore.save(scope: scope,text: text)
    }
    func clearDraft(workspace: UUID) throws {
        guard current != nil, let scope = unlockedDraft, scope.workspace == workspace else { throw APIError.denied }
        try DeviceDraftStore.clear(scope: scope)
    }
    func personalUsage(before:UUID?) async throws -> PersonalProviders.Usage {
        let epoch=generation
        let url=try endpoint("ThinkFrameAPIOrigin",path:before == nil ? "/v1/providers/usage" : "/v1/providers/usage/page")
        let data=try await request(url,method:before == nil ? "GET":"POST",bearer:access(),
                                   body:before.map { ["before":$0.uuidString] })
        guard generation==epoch else {throw APIError.denied}
        return try JSONDecoder().decode(PersonalProviders.Usage.self,from:data)
    }

    func personalProviders(workspace: UUID) async throws -> PersonalProviders {
        let epoch=generation
        let bearer=try await access()
        func read<T: Decodable>(_ route: String, _ type: T.Type) async throws -> T {
            let url = try endpoint("ThinkFrameAPIOrigin", path: "/v1/providers/" + route,
                query: route == "models" ? [URLQueryItem(name:"workspace_id",value:workspace.uuidString)] : [])
            let data = try await request(url, bearer: bearer)
            guard epoch==generation else {throw APIError.denied}
            return try JSONDecoder().decode(type, from: data)
        }
        let policy = try await read("policy", PersonalProviders.Settings.self)
        let keys = try await read("byok", PersonalProviders.Keys.self)
        let usage = try await read("usage", PersonalProviders.Usage.self)
        let models = try await read("models", PersonalProviders.Models.self)
        return PersonalProviders(settings: policy.policy, keys: keys.credentials,
                                 usage: usage, models: models.models)
    }

    func revokePersonalKey(_ id: UUID) async throws {
        let url = try endpoint("ThinkFrameAPIOrigin", path: "/v1/providers/byok/" + id.uuidString)
        _ = try await request(url, method: "DELETE", bearer: access())
    }

    func personalChat(_ model: PersonalProviders.Model, workspace: UUID, prompt: String, requestID:UUID, comparison:Bool) async throws -> String {
        let epoch=generation
        let url = try endpoint("ThinkFrameAPIOrigin", path: "/v1/providers/chat")
        var body: [String: Any] = ["workspace_id": workspace.uuidString, "request_id": requestID.uuidString,"comparison":comparison,
            "provider_key": model.provider_key, "model_id": model.model_id, "max_tokens": min(256,model.max_output_tokens ?? 256),
            "messages": [["role": "user", "content": prompt]], "paid_consent": model.maximum_cost_usd != nil]
        if let cost = model.maximum_cost_usd { body["maximum_cost_usd"] = cost }
        let data = try await request(url, method: "POST", bearer: access(), body: body)
        struct Reply: Decodable {
            let content, provider_key, model_id, finish_reason:String
            let receipt_id:UUID
            let output_tokens:Int
            let cost_usd:Double
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard generation==epoch, reply.provider_key == model.provider_key, reply.model_id == model.model_id,
              ["stop","length"].contains(reply.finish_reason) else { throw APIError.invalidResponse }
        return reply.content + (reply.finish_reason == "length" ? "\n\nOutput limit reached. The response is incomplete." : "") +
            "\n"+String(reply.output_tokens)+" output tokens · USD "+String(reply.cost_usd) +
            "\nReceipt "+reply.receipt_id.uuidString
    }

    func saveProviderPolicy(
        defaultMode: String,
        paidEnabled: Bool,
        explicitConsent: Bool,
        allowed: [String],
        revision: String?,
        dailyLimitUsd: Double,
        monthlyLimitUsd: Double,
        dailyTokens:Int?,monthlyTokens:Int?
    ) async throws {
        let url = try endpoint("ThinkFrameAPIOrigin", path: "/v1/providers/policy")
        let body: [String: Any] = [
            "expected_updated_at": revision as Any? ?? NSNull(),
            "default_mode": defaultMode,
            "paid_enabled": paidEnabled,
            "explicit_consent": explicitConsent,
            "allow_fallback_to_paid": false,
            "daily_spend_limit_usd": dailyLimitUsd,
            "monthly_spend_limit_usd": monthlyLimitUsd,
            "daily_token_limit": dailyTokens as Any? ?? NSNull(),
            "monthly_token_limit": monthlyTokens as Any? ?? NSNull(),
            "allowed_providers": ["local_llama_cpp", "gemini_free"] + (paidEnabled ?
                allowed : []),
        ]
        _ = try await request(url, method: "PUT", bearer: access(), body: body)
    }

    func savePersonalByok(providerKey: String, label: String, apiKey: String, isPaid: Bool, destinationRevision:String?) async throws {
        let url = try endpoint("ThinkFrameAPIOrigin", path: "/v1/providers/byok")
        var body: [String: Any] = [
            "provider_key": providerKey,
            "label": label.isEmpty ? "\(providerKey) key" : label,
            "api_key": apiKey,
            "is_paid": isPaid,
        ]
        if providerKey=="compatible" {
            guard let destinationRevision else { throw APIError.denied }
            body["destination_revision"]=destinationRevision
        }
        _ = try await request(url, method: "POST", bearer: access(), body: body)
    }

    func signOut() async throws {
        let old = current
        invalidateRenewal()
        current = nil
        unlockedDraft = nil
        try SecureSession.clear()
        try DeviceDraftStore.clearAll()
        if let old, let url = try? endpoint("ThinkFrameSupabaseOrigin", path: "/auth/v1/logout", query: [URLQueryItem(name: "scope", value: "local")]) {
            _ = try? await request(url, method: "POST", bearer: old.access, key: publicKey())
        }
    }
}

struct HostedEffectCapacity: Decodable {
    let workspace_id: UUID
    let actor_id: UUID
    let revision: Int
    let enforced: Bool
    let policy_valid_until: String?
    let one_in_flight: Bool
    let scope_status: String
    let own_claimed: Int
    let own_uncertain: Int
}

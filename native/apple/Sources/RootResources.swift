import SwiftUI

private struct RootBudgetField {
    let key,resource,label,unit:String
    let scale,minimum,maximum:Int
    static let all:[RootBudgetField]=[
        .init(key:"local_input_tokens",resource:"local_input",label:"Local input",unit:"tokens",scale:1,minimum:1,maximum:65536),
        .init(key:"local_output_tokens",resource:"local_output",label:"Local output",unit:"tokens",scale:1,minimum:1,maximum:5120),
        .init(key:"gemini_total_tokens",resource:"gemini_total",label:"Gemini total",unit:"tokens",scale:1,minimum:2,maximum:4001280),
        .init(key:"media_requests",resource:"media_requests",label:"Media requests",unit:"operations",scale:1,minimum:1,maximum:14),
        .init(key:"media_wall_seconds",resource:"media_generation_wall",label:"Media processing wall time",unit:"seconds",scale:1000,minimum:1,maximum:3220),
        .init(key:"media_cpu_seconds",resource:"media_cpu_budget",label:"Media CPU budget",unit:"seconds",scale:1000,minimum:1,maximum:6160),
        .init(key:"media_storage_bytes",resource:"media_storage",label:"Media storage",unit:"bytes",scale:1,minimum:44,maximum:7340032),
    ]
    var ledgerUnit:String { scale==1000 ? "milliseconds" : unit }
}

private struct RootResourceSnapshot:Decodable {
    struct Limit:Decodable,Identifiable {
        let resource,unit:String
        let ceiling,reserved,remaining,overcommitted:Int
        var id:String { resource+":"+unit }
    }
    struct Total:Decodable,Identifiable {
        let resource,unit,basis:String
        let reserved,observed:Int?
        let records,unobserved_records:Int
        var id:String { resource+":"+unit+":"+basis }
    }
    struct Record:Decodable,Identifiable {
        let key,node,resource,unit,basis,state:String
        let job_id:UUID
        let reserved,observed,attempt,fence:Int?
        let device,receipt_digest:String?
        var id:String { key }
    }
    let workspace_id,actor_id,root_id:UUID
    let graph_digest:String?
    let observed_at,budget_digest,history_scope,hardware_utilization_status:String
    let budget_revision,records_total:Int
    let limits:[Limit]
    let totals:[Total]
    let records:[Record]
    let records_truncated,media_history_uncertain:Bool
    let hardware_utilization:Double?
}

struct RootResources:View {
    let api:NativeAPI
    let workspace,actor,root:UUID
    let graphDigest:String?
    @State private var snapshot:RootResourceSnapshot?
    @State private var drafts:[String:String]=[:]
    @State private var consent=false
    @State private var busy=false
    @State private var uncertain=false
    @State private var notice=""
    @State private var epoch=UUID()

    var body:some View {
        DisclosureGroup("Objective resources and budget ceilings") {
            Text("Reserved capacity, process-slot occupancy, observed durations and independently reported provider usage use separate units. Missing observations remain unavailable. Hardware utilization is not reported by this ledger.")
            Button("Read current resources") { Task { await send("read") } }
            Text(notice)
            if let current=snapshot {
                Text("Objective: "+root.uuidString+" · Observed: "+current.observed_at).textSelection(.enabled)
                Text("Budget revision \(current.budget_revision)")
                if current.media_history_uncertain { Text("Retained media history contains unresolved accounting. Some historical usage cannot yet be established; its resource holds remain in force.") }
                DisclosureGroup("Graph and budget identity") {
                    Text(current.graph_digest ?? "Graph not bound").textSelection(.enabled)
                    Text(current.budget_digest).textSelection(.enabled)
                }
                if let graphDigest,current.graph_digest != graphDigest {
                    Text("The resource snapshot belongs to a different graph revision. Refresh graph activity before reviewing another operation.")
                }
                ForEach(current.limits) { row in
                    Text(label(row.resource)).font(.headline)
                    Text("Ceiling: "+amount(row.ceiling,row.unit)+" · Reserved: "+amount(row.reserved,row.unit)+" · Remaining: "+amount(row.remaining,row.unit)+" · Overcommitted: "+amount(row.overcommitted,row.unit))
                }
                DisclosureGroup("Review a resource budget revision") {
                    Text("These ceilings govern this objective. Execution and context transfer retain their own exact authorizations. The backend rejects stale revisions, changed reservations and ceilings below outstanding holds.")
                    ForEach(RootBudgetField.all,id:\.key) { field in
                        TextField(field.label+" ("+field.unit+")",text:Binding(
                            get:{drafts[field.key] ?? ""},set:{drafts[field.key]=$0;consent=false}))
                        Text("Allowed range: \(field.minimum)–\(field.maximum) "+field.unit)
                        if let limit=current.limits.first(where:{$0.resource==field.resource && $0.unit==field.ledgerUnit}) {
                            Text("Current: \(limit.ceiling/field.scale) "+field.unit)
                        }
                    }
                    if let proposed=parsedLimits {
                        Text("Exact proposed ceilings").font(.headline)
                        ForEach(RootBudgetField.all,id:\.key) { field in
                            Text(field.label+": "+String(proposed[field.key] ?? field.minimum)+" "+field.unit)
                        }
                    }
                    Toggle("Apply these exact seven ceilings to this objective, using the displayed budget revision and reservation digest",isOn:$consent)
                    Button("Confirm resource budget revision") { Task { await send("configure") } }
                        .disabled(!consent || parsedLimits==nil)
                }.disabled(uncertain || current.budget_revision>=64)
                if current.budget_revision>=64 { Text("The budget revision limit has been reached. Resource reporting remains available.") }
                Text("Usage by evidence source").font(.headline)
                Text("Totals cover retained records. Partial observations include only observed records and retain their missing-record count.")
                if current.totals.isEmpty { Text("No retained resource records were reported.") }
                ForEach(current.totals) { row in
                    Text(label(row.resource)+" · "+label(row.basis)).font(.headline)
                    Text("Reserved: "+amount(row.reserved,row.unit)+" · Observed: "+amount(row.observed,row.unit))
                    Text("Unobserved records: \(row.unobserved_records) of \(row.records)")
                }
                DisclosureGroup("Attribution records (\(current.records.count) of \(current.records_total))") {
                    if current.records_truncated { Text("Details are bounded to 512 records. Totals include all retained records.") }
                    Text("Evidence digests identify the measured prompt, registered compute route or independently verified provider cost receipt according to each record's basis.")
                    ForEach(current.records) { row in
                        Text(row.node+" · "+label(row.resource)+" · "+label(row.basis)).font(.headline)
                        Text("Job: "+row.job_id.uuidString).textSelection(.enabled)
                        Text("Reserved: "+amount(row.reserved,row.unit)+" · Observed: "+amount(row.observed,row.unit))
                        Text("State: "+label(row.state)+" · Attempt: "+(row.attempt.map{String($0)} ?? "Not reported")+" · Fence: "+(row.fence.map{String($0)} ?? "Not reported"))
                        Text("Device: "+(row.device ?? "Not reported"))
                        Text("Evidence digest: "+(row.receipt_digest ?? "Not reported")).textSelection(.enabled)
                    }
                }
            }
        }.disabled(busy).onDisappear { invalidate() }.onChange(of:workspace) { _ in invalidate() }
            .onChange(of:actor) { _ in invalidate() }.onChange(of:root) { _ in invalidate() }
    }

    private func label(_ value:String)->String { value.replacingOccurrences(of:"_",with:" ") }
    private func amount(_ value:Int?,_ unit:String)->String {
        guard let value else { return "Not reported" }
        let seconds=unit=="milliseconds" ? " ("+NSDecimalNumber(decimal:Decimal(value)/1000).stringValue+" seconds)" : ""
        return String(value)+" "+unit+seconds
    }
    private var parsedLimits:[String:Int]? {
        var result:[String:Int]=[:]
        for field in RootBudgetField.all {
            guard let text=drafts[field.key],let value=Int(text),value>=field.minimum,value<=field.maximum else { return nil }
            result[field.key]=value
        }
        return result
    }
    private func invalidate() {
        epoch=UUID();snapshot=nil;drafts=[:];consent=false;busy=false;uncertain=false;notice=""
    }

    @MainActor private func send(_ action:String) async {
        guard !busy else { return }
        let mutation=action=="configure",reviewed=snapshot,limits=parsedLimits,requestEpoch=epoch
        if mutation { guard let reviewed,reviewed.budget_revision<64,!uncertain,consent,limits != nil else { return } }
        busy=true;consent=false;notice=mutation ? "Submitting reviewed resource ceilings…" : "Reading objective resource records…"
        defer { if epoch==requestEpoch { busy=false } }
        do {
            guard try await api.approvalIdentity()==actor,epoch==requestEpoch,!Task.isCancelled else { throw APIError.denied }
            var body:[String:Any]=["operation":"root_resources","root_id":root.uuidString.lowercased(),"action":action]
            if mutation,let reviewed,let limits {
                body["expected_revision"]=reviewed.budget_revision;body["expected_digest"]=reviewed.budget_digest
                body["limits"]=limits;body["consent"]=true
            }
            let data=try await api.templateCommand(workspace,actor,"workflow",body)
            let result=try JSONDecoder().decode(RootResourceSnapshot.self,from:data)
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            guard try await api.approvalIdentity()==actor else { throw APIError.denied }
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            try validate(result)
            if mutation,let reviewed,let limits {
                guard result.budget_revision==reviewed.budget_revision+1,RootBudgetField.all.allSatisfy({field in
                    result.limits.contains(where:{$0.resource==field.resource && $0.unit==field.ledgerUnit && $0.ceiling==limits[field.key]! * field.scale})
                }) else { throw APIError.invalidResponse }
            }
            snapshot=result;uncertain=false;drafts=[:]
            for field in RootBudgetField.all {
                if let row=result.limits.first(where:{$0.resource==field.resource && $0.unit==field.ledgerUnit}),row.ceiling%field.scale==0 {
                    drafts[field.key]=String(row.ceiling/field.scale)
                }
            }
            notice=mutation ? "Resource budget revision confirmed. Reservations and remaining capacity are refreshed. Existing operation reviews may need renewal." : "Authoritative resource records loaded."
        } catch {
            let currentActor=try? await api.approvalIdentity()
            if epoch==requestEpoch {
                if currentActor != actor { snapshot=nil;drafts=[:] }
                if mutation { uncertain=true }
                notice=mutation ? "Budget change is unconfirmed or reservations changed. Read current resources before another change; no retry was sent." : "Resource records are unavailable for this objective and session."
            }
        }
    }

    private func validate(_ value:RootResourceSnapshot) throws {
        let units:Set<String>=["tokens","milliseconds","bytes","operations","slots","effects"]
        let bases:Set<String>=["durable_job","database_clock","tokenizer_reservation","provider_usage","provider_lifecycle","compute_lease","worker_monotonic_clock","workflow_receipt","private_artifact","execution_ceiling"]
        var totalCount=0
        for row in value.totals {
            let (next,overflow)=totalCount.addingReportingOverflow(row.records)
            guard !overflow else { throw APIError.invalidResponse }
            totalCount=next
        }
        guard value.workspace_id==workspace,value.actor_id==actor,value.root_id==root,
              (0...64).contains(value.budget_revision),value.budget_digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
              value.graph_digest==nil || value.graph_digest?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
              value.history_scope=="retained_records",value.hardware_utilization==nil,value.hardware_utilization_status=="not_reported",
              value.limits.count<=24,value.totals.count<=64,value.records_total>=0,value.records.count==min(512,value.records_total),
              value.records_truncated==(value.records_total>value.records.count),Set(value.limits.map(\.id)).count==value.limits.count,
              Set(value.totals.map(\.id)).count==value.totals.count,Set(value.records.map(\.id)).count==value.records.count,
              value.records_total==totalCount,
              value.limits.allSatisfy({units.contains($0.unit) && $0.ceiling>=0 && $0.reserved>=0 && $0.remaining==max(0,$0.ceiling-$0.reserved) && $0.overcommitted==max(0,$0.reserved-$0.ceiling)}),
              value.totals.allSatisfy({units.contains($0.unit) && bases.contains($0.basis) && $0.records>0 && (0...$0.records).contains($0.unobserved_records) &&
                  ($0.reserved==nil || $0.reserved!>=0) && ($0.observed==nil || $0.observed!>=0) && ($0.observed==nil)==($0.unobserved_records==$0.records)}),
              value.records.allSatisfy({units.contains($0.unit) && bases.contains($0.basis) &&
                  ($0.reserved==nil || $0.reserved!>=0) && ($0.observed==nil || $0.observed!>=0) &&
                  ($0.attempt==nil || (0...5).contains($0.attempt!)) && ($0.fence==nil || $0.fence!>=0) &&
                  ($0.receipt_digest==nil || $0.receipt_digest?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil)}) else { throw APIError.invalidResponse }
    }
}

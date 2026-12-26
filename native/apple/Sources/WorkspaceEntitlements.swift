import SwiftUI

private let entitlementFeatureNames=["chat","comparisons","agents","knowledge","workflows","tools","local_inference","gemini_inference","speech","media","cpu_compute","gpu_compute"]
private struct EntitlementLimitField {
    let key,label:String
    let maximum:Int64
    static let all:[EntitlementLimitField]=[
        .init(key:"daily_jobs",label:"Workspace jobs per UTC day",maximum:100000),
        .init(key:"monthly_jobs",label:"Workspace jobs per UTC month",maximum:3100000),
        .init(key:"member_daily_jobs",label:"Jobs per member per UTC day",maximum:100000),
        .init(key:"concurrent_jobs",label:"Queued and running jobs",maximum:128),
        .init(key:"local_input_tokens_monthly",label:"Local input token reservations per UTC month",maximum:9007199254740991),
        .init(key:"local_output_tokens_monthly",label:"Local output token reservations per UTC month",maximum:9007199254740991),
        .init(key:"gemini_tokens_monthly",label:"Gemini token reservations per UTC month",maximum:9007199254740991),
        .init(key:"media_jobs_monthly",label:"Media job reservations per UTC month",maximum:3100000),
        .init(key:"cpu_time_reserved_ms_monthly",label:"CPU reserved milliseconds per UTC month",maximum:9007199254740991),
        .init(key:"gpu_time_reserved_ms_monthly",label:"GPU reserved milliseconds per UTC month",maximum:9007199254740991),
    ]
}
private struct EntitlementDefinition:Decodable {
    let plan_id:UUID
    let name:String
    let seat_limit,member_limit,max_period_days:Int
    let features:[String:Bool]
    let limits:[String:Int64]
    func validate() throws {
        guard !name.isEmpty,name.count<=80,(1...100000).contains(seat_limit),
              (seat_limit...100000).contains(member_limit),(1...366).contains(max_period_days),
              Set(features.keys)==Set(entitlementFeatureNames),Set(limits.keys)==Set(EntitlementLimitField.all.map(\.key)),
              EntitlementLimitField.all.allSatisfy({field in limits[field.key].map{(0...field.maximum).contains($0)}==true})
        else { throw APIError.invalidResponse }
    }
}
private struct EntitlementSnapshot:Decodable {
    struct Plan:Decodable,Identifiable {
        struct Record:Decodable { let state,definition_digest:String;let definition:EntitlementDefinition;let plan_id:UUID }
        let revision:Int
        let plan_id:UUID
        let record:Record
        var id:UUID {plan_id}
    }
    struct Subscription:Decodable {
        let plan_id:UUID
        let revision,definition_revision,period_days:Int
        let definition:EntitlementDefinition
        let state,expires_at,renewal_mode,definition_digest:String
        let renewal_until:String?
    }
    struct Members:Decodable {let members,seats,pending_members,pending_seats:Int}
    struct Usage:Decodable {
        let utc_day,utc_month,resource_basis:String
        let daily_jobs,monthly_jobs,peak_member_daily_jobs,queued_jobs,running_jobs,occupied_operation_slots:Int64
        let resources:[String:String]
        let refunds_applied,hardware_utilization_inferred,provider_usage_inferred,deleted_reservations_reconstructed:Bool
        let resource_history,compute_scope:String
    }
    struct Remaining:Decodable {let members,seats,daily_jobs,monthly_jobs,concurrent_jobs:Int64;let resources:[String:String]}
    let workspace_id,actor_id:UUID
    let revision:Int
    let can_edit,payments_enabled,execution_granted:Bool
    let kind,scope,state:String
    let subscription:Subscription?
    let features:[String:Bool]?
    let members:Members
    let usage:Usage
    let plans:[Plan]
    let supported_features,supported_limits:[String]
    let history:[RouteJSONValue]
    let remaining:Remaining?
    let restriction_only,history_complete:Bool
    let definition_limit,history_limit:Int
    let command_id:UUID?
    let reused:Bool?
    func validate(workspace:UUID,actor:UUID) throws {
        guard workspace_id==workspace,actor_id==actor,revision>=0,!payments_enabled,!execution_granted,
              kind=="internal_execution_policy",scope=="additional_workspace_restrictions",
              ["unmanaged","active","renewal_due","suspended","cancelled","expired"].contains(state),
              plans.count<=64,history.count<=100,Set(plans.map(\.id)).count==plans.count,
              restriction_only,definition_limit==64,history_limit==100,
              Set(supported_features)==Set(entitlementFeatureNames),Set(supported_limits)==Set(EntitlementLimitField.all.map(\.key)),
              usage.resource_basis=="conservative_reserved_capacity",!usage.refunds_applied,
              !usage.hardware_utilization_inferred,!usage.provider_usage_inferred,!usage.deleted_reservations_reconstructed,
              usage.resources.values.allSatisfy({$0.range(of:"^[0-9]{1,40}$",options:.regularExpression) != nil})
        else {throw APIError.invalidResponse}
        for plan in plans {
            try plan.record.definition.validate()
            guard plan.revision>0,plan.plan_id==plan.record.plan_id,plan.plan_id==plan.record.definition.plan_id,
                  ["active","withdrawn"].contains(plan.record.state) else {throw APIError.invalidResponse}
        }
        if let subscription {try subscription.definition.validate()}
    }
}
private struct EntitlementReview {
    let id,actor:UUID
    let revision:Int
    let data:Data
    var display:String {String(decoding:data,as:UTF8.self)}
}

struct WorkspaceEntitlements:View {
    let api:NativeAPI
    let workspace:UUID
    @State private var snapshot:EntitlementSnapshot?
    @State private var notice=""
    @State private var busy=false
    @State private var uncertain=false
    @State private var epoch=UUID()
    @State private var action="define_plan"
    @State private var plan=""
    @State private var entries:[String:String]=[:]
    @State private var featureValues:[String:Bool]=[:]
    @State private var renewal="manual"
    @State private var review:EntitlementReview?
    @State private var confirmed=false
    private let actions=["define_plan","subscribe","withdraw_plan","configure_renewal","renew","restore","suspend","cancel","expire"]

    var body:some View {
        DisclosureGroup("Workspace entitlements and subscription lifecycle") {
            Text("Additional backend restrictions. Active subscriptions do not authorize execution or private context transfer. Real payments remain disabled.")
            Button("Refresh entitlements") {Task{await send(nil)}}
            Text(notice)
            if let current=snapshot {
                Text("State: "+label(current.state)+" · Shared billing revision \(current.revision)")
                Text("Members \(current.members.members), pending invitations \(current.members.pending_members); seats \(current.members.seats), pending seats \(current.members.pending_seats)")
                if let subscription=current.subscription {
                    Text(subscription.definition.name).font(.headline)
                    Text("Plan "+subscription.plan_id.uuidString+" · Definition revision \(subscription.definition_revision) · Subscription revision \(subscription.revision)").textSelection(.enabled)
                    Text("Member limit \(subscription.definition.member_limit) · Seat limit \(subscription.definition.seat_limit) · Expires "+subscription.expires_at)
                    Text("Renewal: "+subscription.renewal_mode+" · Period \(subscription.period_days) days · Authorized end: "+(subscription.renewal_until ?? "No automatic renewal"))
                    DisclosureGroup("Configured feature restrictions and ceilings") {
                        Text("The lifecycle state and current backend policy determine whether admission is available. Definition changes do not replace this immutable subscription snapshot.")
                        ForEach(entitlementFeatureNames,id:\.self){key in Text(label(key)+": "+(current.features?[key]==true ? "Enabled in definition" : "Restricted in definition"))}
                        ForEach(EntitlementLimitField.all,id:\.key){field in Text(field.label+": "+String(subscription.definition.limits[field.key] ?? 0))}
                    }
                } else {Text("No entitlement subscription is configured. Existing execution policies still apply.")}
                DisclosureGroup("Current reserved usage") {
                    Text("UTC day "+current.usage.utc_day+" · UTC month "+current.usage.utc_month)
                    Text("Daily admissions \(current.usage.daily_jobs) · Monthly admissions \(current.usage.monthly_jobs) · Peak member daily admissions \(current.usage.peak_member_daily_jobs)")
                    Text("Queued jobs \(current.usage.queued_jobs) · Running jobs \(current.usage.running_jobs)")
                    Text("Occupied operation slots \(current.usage.occupied_operation_slots); internal graph coordinators are excluded.")
                    Text("Conservative reserved capacity. Refunds, measured hardware utilization and actual provider usage are not inferred.")
                    Text("History: "+current.usage.resource_history+". Deleted reservations are not reconstructed. Compute scope: "+current.usage.compute_scope)
                    ForEach(current.usage.resources.keys.sorted(),id:\.self){key in Text(label(key)+": "+(current.usage.resources[key] ?? "Not reported")+(key.hasSuffix("_ms") ? " milliseconds" : key.contains("tokens") ? " tokens" : " jobs"))}
                }
                if let remaining=current.remaining {
                    DisclosureGroup("Backend-reported remaining capacity") {
                        Text("Remaining capacity does not establish execution authorization or provider readiness.")
                        Text("Members \(remaining.members) · Seats \(remaining.seats) · Daily jobs \(remaining.daily_jobs) · Monthly jobs \(remaining.monthly_jobs) · Operation slots \(remaining.concurrent_jobs)")
                        ForEach(remaining.resources.keys.sorted(),id:\.self){key in Text(label(key)+": "+(remaining.resources[key] ?? "Not reported")+(key.hasSuffix("_ms") ? " milliseconds" : key.contains("tokens") ? " tokens" : " jobs"))}
                    }
                }
                DisclosureGroup("Immutable administrative history") {
                    if !current.history_complete {Text("Most recent 100 entitlement records. Earlier immutable records remain in the ledger.")}
                    ForEach(Array(current.history.enumerated()),id:\.offset){_,item in Text(item.display).textSelection(.enabled)}
                }
                DisclosureGroup("Plan definition snapshots") {
                    ForEach(current.plans){item in
                        DisclosureGroup(item.record.definition.name+" · revision \(item.revision) · "+item.record.state) {
                            Text(item.plan_id.uuidString+" · "+item.record.definition_digest).textSelection(.enabled)
                            Text("Seats \(item.record.definition.seat_limit) · Members \(item.record.definition.member_limit) · Maximum period \(item.record.definition.max_period_days) days")
                            ForEach(entitlementFeatureNames,id:\.self){key in Text(label(key)+": "+(item.record.definition.features[key]==true ? "Enabled in definition" : "Restricted in definition"))}
                            ForEach(EntitlementLimitField.all,id:\.key){field in Text(field.label+": "+String(item.record.definition.limits[field.key] ?? 0))}
                        }
                    }
                }
                if current.can_edit {
                    editor(current).disabled(uncertain)
                    if let pending=review {
                        Text("Exact owner decision").font(.headline)
                        Text("Actor "+pending.actor.uuidString+" · Workspace "+workspace.uuidString+" · Revision \(pending.revision)").textSelection(.enabled)
                        Text(pending.display).textSelection(.enabled)
                        Toggle("Approve this exact change, including any displayed automatic renewal end",isOn:$confirmed)
                        Button("Record confirmed entitlement decision"){Task{await send(pending)}}.disabled(!confirmed || uncertain)
                    }
                } else {Text("Read-only. Owner authority and the entitlement write switch are required.")}
            }
        }.disabled(busy)
            .onChange(of:workspace){_,_ in reset()}
            .onDisappear{reset()}
    }

    @ViewBuilder private func editor(_ current:EntitlementSnapshot)->some View {
        Picker("Action",selection:Binding(get:{action},set:{action=$0;clearReview()})){
            ForEach(actions,id:\.self){value in Text(label(value)).tag(value)}
        }
        if ["define_plan","subscribe","withdraw_plan"].contains(action) {
            Picker("Plan definition",selection:Binding(get:{plan},set:{value in plan=value;loadDraft(current.plans.first{$0.id.uuidString==value}?.record.definition);clearReview()})){
                Text(action=="define_plan" ? "Create a new definition" : "Select exact definition").tag("")
                ForEach(current.plans){entry in Text(entry.record.definition.name+" · revision \(entry.revision) · "+entry.record.state).tag(entry.id.uuidString)}
            }
        }
        if action=="define_plan" {
            entry("Name","name")
            entry("Seat limit (1–100000)","seat_limit")
            entry("Member limit (at least seat limit)","member_limit")
            entry("Maximum period (1–366 days)","max_period_days")
            Text("A new draft starts with restricted features and zero ceilings. Choose each feature and ceiling explicitly.")
            ForEach(entitlementFeatureNames,id:\.self){key in
                Toggle(label(key),isOn:Binding(get:{featureValues[key] ?? false},set:{featureValues[key]=$0;clearReview()}))
            }
            ForEach(EntitlementLimitField.all,id:\.key){field in entry(field.label+" (0–\(field.maximum))",field.key)}
        }
        if ["subscribe","restore","renew","configure_renewal"].contains(action) {
            entry("Subscription period (days)","period_days")
            Picker("Renewal",selection:Binding(get:{renewal},set:{renewal=$0;clearReview()})){
                Text("Manual").tag("manual");Text("Automatic with bounded end date").tag("automatic")
            }
            if renewal=="automatic" {entry("Exact renewal end (YYYY-MM-DDTHH:mm:ssZ)","renewal_until")}
            Text("The backend enforces the selected definition and bounded renewal end. Renewal does not grant execution permission.")
        }
        Button("Review exact owner decision"){prepare(current)}
    }
    private func entry(_ title:String,_ key:String)->some View {
        TextField(title,text:Binding(get:{entries[key] ?? ""},set:{entries[key]=$0;clearReview()}))
    }
    private func clearReview(){review=nil;confirmed=false}
    private func label(_ value:String)->String{value.replacingOccurrences(of:"_",with:" ")}
    private func reset(){epoch=UUID();snapshot=nil;review=nil;confirmed=false;busy=false;uncertain=false;notice="";plan="";entries=[:];featureValues=[:]}
    private func loadDraft(_ value:EntitlementDefinition?){
        entries=["name":value?.name ?? "","seat_limit":String(value?.seat_limit ?? 1),"member_limit":String(value?.member_limit ?? 1),
                 "max_period_days":String(value?.max_period_days ?? 30),"period_days":String(snapshot?.subscription?.period_days ?? 30),"renewal_until":""]
        for field in EntitlementLimitField.all{entries[field.key]=String(value?.limits[field.key] ?? 0)}
        featureValues=value?.features ?? Dictionary(uniqueKeysWithValues:entitlementFeatureNames.map{($0,false)})
        renewal="manual"
    }
    private func whole(_ key:String,_ low:Int64,_ high:Int64)throws->Int64 {
        guard let text=entries[key],text.range(of:"^[0-9]{1,16}$",options:.regularExpression) != nil,
              let number=Int64(text),(low...high).contains(number) else {throw APIError.invalidResponse}
        return number
    }
    private func prepare(_ current:EntitlementSnapshot){
        guard current.can_edit,!uncertain else{return}
        do {
            let id=UUID()
            var command:[String:Any]=["id":id.uuidString.lowercased(),"revision":current.revision,"consent":true,"action":action]
            let chosen=current.plans.first{$0.id.uuidString==plan}
            if action=="define_plan" {
                let name=(entries["name"] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                guard !name.isEmpty,name.count<=80,name.rangeOfCharacter(from:.controlCharacters)==nil else{throw APIError.invalidResponse}
                let seats=try whole("seat_limit",1,100000),members=try whole("member_limit",seats,100000)
                var limits:[String:Int64]=[:]
                for field in EntitlementLimitField.all{limits[field.key]=try whole(field.key,0,field.maximum)}
                command["definition"]=["plan_id":(chosen?.id ?? UUID()).uuidString.lowercased(),"name":name,"seat_limit":seats,"member_limit":members,
                    "max_period_days":try whole("max_period_days",1,366),"features":Dictionary(uniqueKeysWithValues:entitlementFeatureNames.map{($0,featureValues[$0] ?? false)}),"limits":limits]
            } else {
                if ["subscribe","withdraw_plan"].contains(action) {
                    guard let chosen else{throw APIError.invalidResponse}
                    command["plan_id"]=chosen.id.uuidString.lowercased();command["plan_revision"]=chosen.revision
                }
                if ["subscribe","restore","renew","configure_renewal"].contains(action) {
                    command["period_days"]=try whole("period_days",1,366);command["renewal_mode"]=renewal
                    if renewal=="automatic" {
                        let expiry=entries["renewal_until"] ?? ""
                        guard ISO8601DateFormatter().date(from:expiry) != nil else{throw APIError.invalidResponse}
                        command["renewal_until"]=expiry
                    } else {command["renewal_until"]=NSNull()}
                }
            }
            let data=try JSONSerialization.data(withJSONObject:command,options:[.prettyPrinted,.sortedKeys])
            guard data.count<=16384 else{throw APIError.invalidResponse}
            review=EntitlementReview(id:id,actor:current.actor_id,revision:current.revision,data:data);confirmed=false
            notice="Review the exact frozen command. Saving requires a separate confirmation."
        } catch {clearReview();notice="Complete all fields using whole resource units and a valid UTC renewal expiry."}
    }
    @MainActor private func send(_ pending:EntitlementReview?)async {
        guard !busy else{return}
        let token=epoch,prior=snapshot
        if pending != nil && (!confirmed || uncertain || prior?.can_edit != true){return}
        busy=true;confirmed=false
        defer{if token==epoch{busy=false;review=nil}}
        do {
            let actor=try await api.approvalIdentity()
            guard token==epoch else{return}
            var body:[String:Any]=[:]
            if let pending {
                guard pending.actor==actor,pending.revision==prior?.revision,
                      let change=try JSONSerialization.jsonObject(with:pending.data) as? [String:Any] else{throw APIError.denied}
                body["change"]=change
            }
            let data=try await api.templateCommand(workspace,actor,"entitlements",body)
            guard token==epoch,try await api.approvalIdentity()==actor else{return}
            let result=try JSONDecoder().decode(EntitlementSnapshot.self,from:data)
            try result.validate(workspace:workspace,actor:actor)
            if let pending {guard result.command_id==pending.id,result.reused != nil,result.revision>pending.revision else{throw APIError.invalidResponse}}
            guard token==epoch else{return}
            snapshot=result;uncertain=false;loadDraft(result.plans.first{$0.id.uuidString==plan}?.record.definition)
            notice=pending==nil ? "Current restrictions and retained usage loaded." : "Exact entitlement decision confirmed. Current shared billing revision is refreshed."
        } catch {
            if token==epoch {
                if pending != nil {uncertain=true} else {snapshot=nil}
                notice=pending==nil ? "Entitlements unavailable for this session or workspace." : "Change unconfirmed. Refresh the ledger before another decision; no retry was sent."
            }
        }
    }
}

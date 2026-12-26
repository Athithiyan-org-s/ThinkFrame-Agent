import SwiftUI

struct Administration: View {
    let api:NativeAPI
    let workspace:UUID
    @State private var actor:UUID?
    @State private var panel="Daily"
    @State private var busy=false
    @State private var message=""
    @State private var revision:Int?
    @State private var report=""
    @State private var rows:[String]=[]
    @State private var first=""
    @State private var second=""
    @State private var enabled=false
    @State private var confirm=false
    @State private var rules=Set<JobRule>()
    @State private var statement:InternalReport?

    var body:some View {
        Form {
            NavigationLink("Team access"){TeamAdmin(api:api,workspace:workspace).id(workspace)}
            NavigationLink("Internal plans and invoices"){BillingView(api:api,workspace:workspace)}
            Picker("Report",selection:$panel){
                ForEach(["Daily","Capacity","Roles","Statements"],id:\.self){ Text($0).tag($0) }
            }.onChange(of:panel){_,_ in clear()}
            Button("Load report"){send(false)}
            if busy {ProgressView()}
            if !message.isEmpty { Text(message) }
            ForEach(Array(rows.enumerated()),id:\.offset){ _,row in Text(verbatim:row) }
            if !report.isEmpty {
                DisclosureGroup("Full report and change history"){
                    Text(verbatim:report).textSelection(.enabled)
                    ShareLink(item:report){Text("Export private report")}
                }
            }
            if revision != nil {
                Section("Owner controls"){
                    if panel=="Statements" {
                        if let statement {StatementTools(report:statement){ send(true,record:$0) }}
                        Text("Reporting uses verified free usage. This control grants no paid access.")
                    } else if panel=="Roles" {JobRestrictions(rules:$rules)} else {
                        Text("Blank removes this ceiling. Zero blocks new durable jobs. Existing jobs keep their current state.")
                        TextField(panel=="Daily" ? "Jobs per day":"Jobs per month",text:$first)
                        if panel=="Capacity" { TextField("Jobs per member per day",text:$second) }
                    }
                    Button(panel=="Statements" ? (enabled ? "Disable free reporting":"Enable free reporting"):(panel=="Roles" ? "Save restrictions":"Save limits")){
                        confirm=true
                    }.alert("Apply changes to this workspace?",isPresented:$confirm){
                        Button("Confirm"){ send(true) }
                        Button("Cancel",role:.cancel){}
                    }
                }
            }
        }.disabled(busy).navigationTitle("Usage and limits")
    }

    private func clear(){
        message="";report="";rows=[];revision=nil;statement=nil;rules=[];first="";second="";enabled=false
    }
    private func limit(_ text:String,_ maximum:Int)throws->Any{
        if text.isEmpty{return NSNull()}
        guard let n=Int(text),String(n)==text,(0...maximum).contains(n) else{throw APIError.configuration}
        return n
    }
    private func send(_ edit:Bool, record:[String:Any]?=nil){
        guard !busy else{return}
        busy=true
        Task { @MainActor in
            defer{busy=false}
            do{
                let user=try await api.approvalIdentity()
                guard actor==nil || actor==user else{throw APIError.denied}
                actor=user
                var cmd:[String:Any]=[:]
                if panel=="Capacity"{cmd["timeline"]=true}
                if panel=="Capacity" || panel=="Roles"{cmd["scope"]=panel.lowercased()}
                if edit {
                    guard let revision else{throw APIError.denied}
                    cmd["revision"]=revision
                    switch panel{
                    case "Daily": cmd["daily_jobs"]=try limit(first,100000)
                    case "Capacity":
                        cmd["monthly"]=try limit(first,3100000)
                        cmd["member_daily"]=try limit(second,100000)
                    case "Roles":
                        cmd["restrictions"]=JobRule.all.filter{rules.contains($0)}.map{["role":$0.role,"kind":$0.kind]}
                    case "Statements":
                        if let record {cmd.merge(record){old,_ in old}}
                        else {cmd["enabled"] = !enabled}
                    default: throw APIError.denied
                    }
                }
                let data=try await api.templateCommand(workspace,user,panel=="Statements" ? "statements":"limits",cmd)
                guard let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],
                      raw["workspace_id"] as? String==workspace.uuidString.lowercased(),
                      let version=raw["revision"] as? Int, version>=0,let canEdit=raw["can_edit"] as? Bool,
                      !edit || version==(revision ?? -2)+(record==nil ? 1:0),
                      try await api.approvalIdentity()==user else{throw APIError.invalidResponse}
                clear()
                if canEdit {revision=version}
                func value(_ item:[String:Any],_ name:String)->String{
                    if let s=item[name] as? String{return s}
                    if let n=item[name] as? Int{return String(n)}
                    return ""
                }
                func records(_ key:String)->[[String:Any]]{raw[key] as? [[String:Any]] ?? []}
                switch panel{
                case "Daily":
                    first=value(raw,"daily_jobs")
                    rows=["Admitted today · "+value(raw,"admissions")+" / "+(first.isEmpty ? "no ceiling":first)]
                    for item in records("activity"){
                        rows.append(value(item,"kind")+" · "+value(item,"succeeded")+" succeeded · "+value(item,"failed")+" failed · "+value(item,"active")+" active")
                    }
                case "Capacity":
                    first=value(raw,"monthly");second=value(raw,"member_daily")
                    rows=["Month admissions · "+value(raw,"month_admitted"),"Peak member · "+value(raw,"peak_member")]
                    guard let counts=raw["daily_counts"] as? [Int],(1...31).contains(counts.count),
                          counts.allSatisfy({$0>=0 && $0<=9007199254740991}) else {throw APIError.invalidResponse}
                    func quota(_ key:String)->String {raw[key] is Int ? value(raw,key):"uncapped"}
                    rows.append("Capacity · "+value(raw,"status").replacingOccurrences(of:"_",with:" "))
                    rows.append("Remaining today · "+quota("remaining_today")+" · This month · "+quota("remaining_month"))
                    if raw["even_daily_share"] is Int {rows.append("Even daily share through month end · "+quota("even_daily_share"))}
                    rows.append("Workspace ceilings warn at 90%. Member, role and provider limits still apply.")
                    for (i,n) in counts.enumerated().reversed().prefix(7){rows.append("Day "+String(i+1)+" UTC · "+String(n)+" admissions")}
                    rows.append("Retained leases started this UTC month · reserved time only")
                    for item in records("compute"){
                        let title=value(item,"workload")+" · "+value(item,"device_class")
                        let counts=value(item,"attempts")+" attempts · "+value(item,"active")+" active"
                        let outcomes=value(item,"succeeded")+" succeeded · "+value(item,"interrupted")+" interrupted"
                        rows.append([title,counts,outcomes,value(item,"lease_ms")+" ms reserved"].joined(separator:" · "))
                    }
                    for item in records("roles"){
                        rows.append(value(item,"role")+" · "+value(item,"calls")+" calls · "+value(item,"outputs")+" output tokens")
                    }
                case "Roles":
                    guard let restrictions=raw["restrictions"] as? [[String:Any]] else{throw APIError.invalidResponse}
                    for item in restrictions {
                        let rule=JobRule(role:value(item,"role"),kind:value(item,"kind"))
                        guard JobRule.all.contains(rule),rules.insert(rule).inserted else{throw APIError.invalidResponse}
                    }
                    rows=records("restrictions").map{value($0,"role")+" cannot queue "+value($0,"kind")}
                    if rows.isEmpty{rows=["No extra role restrictions."]}
                default:
                    guard let active=raw["enabled"] as? Bool else{throw APIError.invalidResponse}
                    statement=try JSONDecoder().decode(InternalReport.self,from:data)
                    enabled=active
                    rows=[enabled ? "Free reporting active":"Free reporting off"]
                    for item in records("statements"){
                        guard value(item,"cost_status")=="zero_verified" else{throw APIError.invalidResponse}
                        rows.append(value(item,"month")+" · "+value(item,"receipts")+" receipts · "+value(item,"total_tokens")+" tokens")
                    }
                    for item in records("quotes"){
                        guard value(item,"workspace_id")==workspace.uuidString.lowercased(),
                              value(item,"amount_due_minor")=="0" else{throw APIError.invalidResponse}
                        rows.append(value(item,"plan_name")+" · "+value(item,"seats")+" seats · nothing due")
                    }
                }
                if edit {message="Workspace changes saved."}
                report=String(decoding:try JSONSerialization.data(withJSONObject:raw,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
            }catch{
                clear();message="Report or change unconfirmed. Reload to check access, ceilings and revision."
            }
        }
    }
}

struct TeamMember:Decodable,Identifiable {
    let id,user_id:UUID
    let role,status:String
}

private struct TeamAdmin:View {
    let api:NativeAPI
    let workspace:UUID
    @State private var members:[TeamMember]=[]
    @State private var actor:UUID?
    @State private var selected:UUID?
    @State private var choice=""
    @State private var notice=""
    @State private var busy=false

    private func load(_ target:UUID?=nil,_ role:String?=nil){
        guard !busy else{return}
        busy=true
        selected=nil
        Task { @MainActor in
            defer {busy=false}
            do{
                let user=try await api.approvalIdentity()
                guard target==nil || actor==user else{throw APIError.denied}
                let result=try await api.team(workspace,actor:user,target:target,role:role)
                guard !Task.isCancelled else{return}
                actor=user
                members=result
                notice="Loaded current membership."
            }catch{
                members=[]
                notice="Membership unavailable. Reload before repeating changes."
            }
        }
    }

    var body:some View {
        List {
            Button("Refresh membership"){load()}
            Text(notice)
            if busy {ProgressView()}
            ForEach(members){member in
                Section {
                    Text(member.user_id.uuidString).textSelection(.enabled)
                    Text(member.role+" · "+member.status)
                    if member.role != "owner" && member.user_id != actor {
                        Menu("Manage access"){
                            ForEach(["admin","manager","member","viewer","remove"],id:\.self){value in
                                Button(value){selected=member.user_id;choice=value}.disabled(member.role==value)
                            }
                        }
                        if selected==member.user_id {
                            Button(choice=="remove" ? "Confirm removal":"Confirm role "+choice,role:.destructive){
                                load(member.user_id,choice=="remove" ? nil:choice)
                            }
                            Button("Cancel"){selected=nil}
                        }
                    }
                }
            }
        }.disabled(busy).navigationTitle("Team access")
    }
}

import SwiftUI

struct JobRule: Codable, Hashable {
    let role:String
    let kind:String
    static let roles=["admin","manager","member"]
    static let kinds=["chat_response","comparison","agent_run","knowledge_ingest","team_run",
                      "workflow_run","local_chat","gemini_chat","local_speech","neural_media","model_training"]
    static let all=roles.flatMap{ role in kinds.map{JobRule(role:role,kind:$0)} }
}

struct JobRestrictions: View {
    @Binding var rules:Set<JobRule>
    var body:some View {
        Text("Checked jobs are blocked for new requests. Clearing a restriction keeps all other authorization rules in place.")
        ForEach(JobRule.roles,id:\.self){role in
            DisclosureGroup(role.capitalized){
                ForEach(JobRule.all.filter{$0.role==role},id:\.self){rule in
                    Toggle("Block "+rule.kind.replacingOccurrences(of:"_",with:" "),isOn:Binding(
                        get:{rules.contains(rule)},
                        set:{if $0 {rules.insert(rule)} else {rules.remove(rule)}}
                    ))
                }
            }
        }
    }
}

struct InternalReport:Decodable {
    struct Statement:Decodable {let month:String}
    struct Document:Decodable,Identifiable {let id:UUID;let month:String}
    struct Estimate:Decodable,Identifiable {
        let id,statement_id:UUID
        let currency,plan_name:String
        let estimate_minor,amount_due_minor:Int
        let voided_at:String?
    }
    let current_month:String
    let enabled:Bool
    let documents:[Document]
    let statements:[Statement]
    let quotes:[Estimate]
}

struct StatementTools: View {
    let report:InternalReport
    let apply:([String:Any])->Void
    @State private var title=""
    @State private var seats=""
    @State private var unit=""
    @State private var currency="USD"
    @State private var question=""
    @State private var change:[String:Any]?

    private var terms:(Int,Int)?{
        guard let count=Int(seats),let price=Int(unit),
              String(count)==seats,String(price)==unit,(1...100000).contains(count),
              (0...100000000).contains(price),!name.isEmpty,name.count<=80 else{return nil}
        return (count,price)
    }
    private var name:String {title.trimmingCharacters(in:.whitespacesAndNewlines)}
    private func ask(_ text:String,_ cmd:[String:Any]){ question=text;change=cmd }

    var body:some View {
        DisclosureGroup("Closed months and internal estimates"){
            Text("All amounts use minor currency units. Estimates create no charge or entitlement.")
            if report.enabled {
                ForEach(report.statements.map(\.month),id:\.self){month in
                    if month<report.current_month && !report.documents.contains(where:{$0.month==month}){
                        Button("Issue statement for "+month){
                            ask("Save an immutable statement for "+month+"?",["issue_month":month])
                        }
                    }
                }
                if !report.documents.isEmpty {
                    TextField("Plan name",text:$title)
                    TextField("Seats",text:$seats).keyboardType(.numberPad)
                    TextField("Monthly price per seat in minor units",text:$unit).keyboardType(.numberPad)
                    Picker("Currency",selection:$currency){
                        ForEach(["USD","EUR","GBP","INR"],id:\.self){Text($0).tag($0)}
                    }
                }
            }
            ForEach(report.documents){document in
                if let quote=report.quotes.first(where:{$0.statement_id==document.id && $0.voided_at==nil}){
                    Text(document.month+" · "+quote.plan_name+" · "+quote.currency+" "+String(quote.estimate_minor)+" minor units")
                    Button("Void estimate for "+document.month,role:.destructive){
                        ask("Void the "+quote.plan_name+" estimate for "+document.month+"?",
                            ["quote":["action":"void","id":quote.id.uuidString.lowercased(),"consent":true] as [String:Any]])
                    }
                }else if report.enabled {
                    Button("Estimate for "+document.month){
                        guard let (count,price)=terms else{return}
                        let quote:[String:Any]=["action":"create","id":UUID().uuidString.lowercased(),
                            "statement_id":document.id.uuidString.lowercased(),"plan_name":name,"currency":currency,
                            "seats":count,"monthly_unit_minor":price,"consent":true]
                        ask("Save \(name) for \(document.month)? \(count) seats × \(price) = \(count*price) \(currency) minor units. Nothing due.",["quote":quote])
                    }.disabled(terms==nil)
                }
            }
        }.alert("Internal reporting",isPresented:Binding(get:{change != nil},set:{if !$0{change=nil}}),presenting:change){ command in
            Button("Confirm"){ apply(command) }
            Button("Cancel",role:.cancel){}
        }message:{_ in Text(question)}
    }
}

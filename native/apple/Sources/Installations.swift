import SwiftUI

private struct InstallOffer:Identifiable {
    let id:UUID
    let title,detail:String
    let command:[String:Any]
}

struct Installations:View {
    let api:NativeAPI
    let workspace:UUID
    let kind:String
    @State private var actor:UUID?
    @State private var search=""
    @State private var mode="catalog"
    @State private var offset=0
    @State private var offers:[InstallOffer]=[]
    @State private var preview=""
    @State private var history=""
    @State private var selected:InstallOffer?
    @State private var pending:InstallOffer?
    @State private var more=false
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()

    var body:some View {
        Form {
            Text("Copies have no credentials, private source access or execution grants. Review the full template. Uninstall removes unchanged copies. Detach preserves all local versions. Installation requires an exact compatibility review; worker readiness and execution authorization remain separate.")
            TextField("Title, project or copy ID",text:$search).onChange(of:search){_,_ in clear()}
            Picker("Show",selection:$mode) {
                Text("Published").tag("catalog")
                Text("Installed").tag("installed")
            }.onChange(of:mode){_,_ in clear()}
            Button("Search"){send(0)}
            Text(notice)
            if !preview.isEmpty {
                DisclosureGroup("Full results and permission requirements"){Text(verbatim:preview).textSelection(.enabled)}
            }
            ForEach(offers){ offer in
                DisclosureGroup(offer.title){
                    Text(verbatim:offer.detail).textSelection(.enabled)
                    Button("Review "+offer.title){prepare(offer)}
                }
            }
            if offset>0 {Button("Previous"){send(offset-10)}}
            if more {Button("Next"){send(offset+10)}}
            if !history.isEmpty {DisclosureGroup("Most recent 50 installation decisions"){Text(verbatim:history).textSelection(.enabled)}}
            if let pending {
                Section("Exact installation review") {
                    Text(verbatim:pending.detail).textSelection(.enabled)
                    Button("Confirm "+pending.title){selected=pending}
                    Button("Discard review"){self.pending=nil}
                }
            }
        }.disabled(busy).navigationTitle("Template manager")
        .alert(item:$selected){ item in
            Alert(title:Text(item.title),message:Text("Approve the displayed publisher, source fingerprint, copy identity and revision? No execution authority transfers. Uninstall removes an unchanged copy; detach keeps its local versions."),
                  primaryButton:.default(Text("Confirm")){send(offset,item)},secondaryButton:.cancel())
        }
        .onDisappear{invalidate()}.onChange(of:workspace){_,_ in invalidate()}.onChange(of:kind){_,_ in invalidate()}
    }

    private func clear(){
        offers=[];preview="";history="";more=false;offset=0;selected=nil;pending=nil
    }
    private func invalidate(){epoch=UUID();clear();actor=nil;busy=false;notice=""}

    private func requirements(_ publication:[String:Any]?)->String {
        guard let content=publication?["content"] as? [String:Any] else{return "Publication unavailable. Existing installation records remain authoritative."}
        var lines=["Declared template requirements. Installation does not execute these operations."]
        if let nodes=content["plan"] as? [[String:Any]] {
            for node in nodes {
                let input=(node["from_node"] as? String).map{"Result of "+$0} ?? (node["input"] as? String ?? "Input unavailable")
                var condition="No condition"
                if let rule=node["when"] as? [String:Any],let parent=rule["node"] as? String,let field=rule["field"] as? String {
                    condition=parent+"."+field+((rule["matches"]==nil || rule["matches"] is NSNull) ? " must be present" : " equals "+String(describing:rule["matches"]!))
                }
                lines.append((node["id"] as? String ?? "Node")+" · "+(node["tool"] as? String ?? "Tool")+"\nInput: "+input+"\nCondition: "+condition)
            }
        } else if let objective=content["objective"] as? String {
            lines.append("Objective: "+objective+"\nRequested output ceiling: "+String(describing:content["max_output"] ?? "Not reported")+" tokens. A registered local model and independent execution authorization are required.")
        }
        return lines.joined(separator:"\n\n")
    }

    private func prepare(_ offer:InstallOffer){
        guard !busy else{return}
        pending=nil
        guard ["install","upgrade"].contains(offer.command["operation"] as? String ?? "") else{pending=offer;return}
        let token=epoch;busy=true
        Task { @MainActor in
            defer{if token==epoch{busy=false}}
            do {
                let user=try await api.approvalIdentity()
                guard token==epoch else{return}
                guard actor==user else{throw APIError.denied}
                var body:[String:Any]=["operation":"template_review","kind":kind,"action":offer.command["operation"]!]
                for key in ["copy_id","copy_revision","publisher","source_id","source_revision","fingerprint"] {body[key]=offer.command[key]}
                let data=try await api.templateCommand(workspace,user,"library",body)
                guard token==epoch,try await api.approvalIdentity()==user else{return}
                guard let review=try JSONSerialization.jsonObject(with:data) as? [String:Any],
                    review["schema"] as? String=="thinkframe.template-review.v1",review["actor_id"] as? String==user.uuidString.lowercased(),
                    review["workspace_id"] as? String==workspace.uuidString.lowercased(),review["kind"] as? String==kind,
                    review["action"] as? String==offer.command["operation"] as? String,
                    review["copy_revision"] as? Int==offer.command["copy_revision"] as? Int,
                    review["source_revision"] as? Int==offer.command["source_revision"] as? Int,
                    ["copy_id","publisher","source_id","fingerprint"].allSatisfy({review[$0] as? String==offer.command[$0] as? String}),
                    review["execution_authorized"] as? Bool==false,review["grants_inherited"] as? Bool==false,
                    let digest=review["review_digest"] as? String,digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                    let manifest=review["manifest"] as? [String:Any],manifest["kind"] as? String==kind,
                    manifest["supported"] as? Bool==true,manifest["execution_authorized"] as? Bool==false,
                    let policy=review["policy"] as? [String:Any],policy["installation_copies_data_only"] as? Bool==true else{throw APIError.invalidResponse}
                var command=offer.command;command["review_digest"]=digest
                let description=String(decoding:try JSONSerialization.data(withJSONObject:review,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
                let exact=String(decoding:try JSONSerialization.data(withJSONObject:command,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
                let support=manifest["declared_support_ceiling"] is NSNull ? "\nNo specialist support ceiling is declared; runtime execution requires a separate resource review.":""
                pending=InstallOffer(id:offer.id,title:offer.title,detail:offer.detail+"\n\nExact compatibility, dependency and permission review\n"+description+"\nInstallation copies data only. Actual prompt measurement and execution authorization are separate."+support+"\n\nExact command\n"+exact,command:command)
                notice="Exact source, copy and listing review received. Read it before confirming."
            } catch {if token==epoch{pending=nil;notice="Exact review unavailable. Refresh the catalog before another decision."}}
        }
    }

    private func send(_ start:Int,_ choice:InstallOffer?=nil){
        guard !busy else{return}
        let token=epoch
        busy=true
        Task { @MainActor in
            defer{if token==epoch{busy=false}}
            do{
                let user=try await api.approvalIdentity()
                guard token==epoch else{return}
                guard actor==nil || actor==user else{throw APIError.denied}
                actor=user
                var body:[String:Any]=["operation":"installations","kind":kind,"query":search,"offset":start,"action":mode]
                if let choice {
                    var change=choice.command
                    change["consent"]=true
                    change["id"]=choice.id.uuidString.lowercased()
                    if change["copy_id"]==nil {change["copy_id"]=UUID().uuidString.lowercased()}
                    body["change"]=change
                }
                let data=try await api.templateCommand(workspace,user,"library",body)
                guard token==epoch,try await api.approvalIdentity()==user else{return}
                guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any],
                      result["actor_id"] as? String==user.uuidString.lowercased(),
                      result["workspace_id"] as? String==workspace.uuidString.lowercased(),
                      result["kind"] as? String==kind,result["review_before_install"] as? Bool==true,result["execution_authorized"] as? Bool==false,let entries=result["entries"] as? [[String:Any]],
                      entries.count<=10,let events=result["history"] as? [[String:Any]],events.count<=50 else{throw APIError.invalidResponse}
                if let choice {
                    let operation=choice.command["operation"] as? String ?? ""
                    let expected=(choice.command["copy_revision"] as? Int ?? -1)+(["install","upgrade"].contains(operation) ? 1 : 0)
                    guard result["command_id"] as? String==choice.id.uuidString.lowercased(),result["reused"] is Bool,
                        let receipt=result["receipt"] as? [String:Any],receipt["id"] as? String==choice.id.uuidString.lowercased(),
                        receipt["action"] as? String==operation,receipt["copy_revision"] as? Int==expected,
                        receipt["source_revision"] as? Int==choice.command["source_revision"] as? Int,
                        ["copy_id","publisher","source_id","fingerprint","review_digest"].allSatisfy({receipt[$0] as? String==choice.command[$0] as? String})
                    else{throw APIError.invalidResponse}
                }
                func display(_ object:Any)throws->String{
                    String(decoding:try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
                }
                var list:[InstallOffer]=[]
                for entry in entries {
                    guard entry["grants_inherited"] as? Bool==false,let commands=entry["actions"] as? [[String:Any]] else{throw APIError.invalidResponse}
                    let publication=entry["publication"] as? [String:Any]
                    let copy=entry["installation"] as? [String:Any]
                    let name=(publication?["title"] as? String) ?? (copy?["copy_id"] as? String) ?? "Template"
                    for command in commands {
                        guard let op=command["operation"] as? String,["install","upgrade","uninstall","detach"].contains(op),
                              let version=command["source_revision"] as? Int,(1...100).contains(version),let fingerprint=command["fingerprint"] as? String,
                              fingerprint.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
                              UUID(uuidString:command["publisher"] as? String ?? "") != nil,UUID(uuidString:command["source_id"] as? String ?? "") != nil
                        else{throw APIError.invalidResponse}
                        let commandID=UUID()
                        var frozen=command;frozen["id"]=commandID.uuidString.lowercased()
                        if frozen["copy_id"]==nil {frozen["copy_id"]=UUID().uuidString.lowercased()}
                        let detail="Actor "+user.uuidString+" · Workspace "+workspace.uuidString+"\n"+requirements(publication)+"\n\nFull template and requirements\n"+(try display(entry))+"\n\nExact decision\n"+(try display(frozen))
                        list.append(InstallOffer(id:commandID,title:"\(op) · \(name) v\(version)",detail:detail,command:frozen))
                    }
                }
                offset=start;more=entries.count==10 && start<30000;offers=list
                preview=try display(entries);history=try display(events)
                pending=nil
                notice=choice==nil ? "\(entries.count) results." : "Exact command confirmed in durable installation history. Current catalog refreshed; copies remain inert."
            }catch{if token==epoch{clear();notice="Listing or decision unconfirmed. Refresh installations and history before another decision; no retry was sent."}}
        }
    }
}

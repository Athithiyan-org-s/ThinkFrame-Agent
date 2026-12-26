import SwiftUI

private struct MarketplaceDecision:Identifiable {
    let id:UUID
    let actor:UUID
    let command:[String:Any]
    let detail:String
}

struct MarketplaceGovernance:View {
    let api:NativeAPI
    let workspace:UUID
    let kind:String
    @State private var actor:UUID?
    @State private var view:[String:Any]?
    @State private var query=""
    @State private var mode="list"
    @State private var offset=0
    @State private var targetPublisher:String?
    @State private var targetSource:String?
    @State private var selected:[String:Any]?
    @State private var action="share_users"
    @State private var reason=""
    @State private var recipients:Set<String>=[]
    @State private var groupID=""
    @State private var expires=""
    @State private var pending:MarketplaceDecision?
    @State private var confirmed=false
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()

    private var entries:[[String:Any]] {view?["entries"] as? [[String:Any]] ?? []}
    private var groups:[[String:Any]] {view?["groups"] as? [[String:Any]] ?? []}
    private var contacts:[[String:Any]] {view?["recipients"] as? [[String:Any]] ?? []}
    private var administrator:Bool {view?["can_admin"] as? Bool==true}
    private func display(_ value:Any)->String {guard let data=try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]) else{return "Unavailable"};return String(decoding:data,as:UTF8.self)}
    private func digest(_ value:Any?)->Bool {guard let value=value as? String else{return false};return value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}

    var body:some View {
        Form {
            Section("Publication and private sharing") {
                Text("Authors control publication and sharing of their latest definitions. Administrators can restrict listings. Restoration leaves a listing withdrawn until its author shares it again. No credentials, private context access or execution grants transfer.")
                TextField("Title or project",text:$query).onChange(of:query){_,_ in view=nil;selected=nil;discard()}
                Button("Read current records"){load("list",0)}
                Text(notice).textSelection(.enabled)
                if let actor {Text("Actor "+actor.uuidString+" · Workspace "+workspace.uuidString)}
            }
            if view != nil {
                Section("Current author and administrator scope") {
                    Text(administrator ? "Administrator controls available" : "Author controls only")
                    if entries.isEmpty {Text("No matching retained definitions.")}
                    ForEach(Array(entries.enumerated()),id:\.offset){_,entry in
                        if let listing=entry["listing"] as? [String:Any],let title=entry["title"] as? String {
                            DisclosureGroup(title+" · "+(listing["status"] as? String ?? "Unavailable")) {
                                Text(verbatim:display(entry)).textSelection(.enabled)
                                if entry["can_manage"] as? Bool==true {
                                    if listing["blocked"] as? Bool==false,(entry["manifest"] as? [String:Any])?["supported"] as? Bool==true {
                                        if administrator {Button("Review workspace publication"){select(entry,"publish")}}
                                        Button("Review selected recipients"){select(entry,"share_users")}
                                        if !groups.isEmpty {Button("Review private project group"){select(entry,"share_group")}}
                                    }
                                    Button("Review withdrawal"){select(entry,"withdraw")}
                                }
                                if entry["can_moderate"] as? Bool==true {
                                    Button(listing["blocked"] as? Bool==true ? "Review restoration":"Review restriction"){
                                        select(entry,listing["blocked"] as? Bool==true ? "restore":"restrict")
                                    }
                                }
                                Button("Read immutable governance history"){load("history",0,entry["publisher"] as? String,entry["source_id"] as? String)}
                            }
                        }
                    }
                    if offset>0 {Button("Previous records"){load(mode,max(0,offset-(mode=="history" ? 50:30)),targetPublisher,targetSource)}}
                    if offset+(mode=="history" ? 50:30)<=30000 && (mode=="history" ? view?["history_complete"] as? Bool==false : entries.count==30 || view?["recipients_complete"] as? Bool==false) {
                        Button("Next records and authorized contacts"){load(mode,offset+(mode=="history" ? 50:30),targetPublisher,targetSource)}
                    }
                    DisclosureGroup("Governance history") {Text(verbatim:display(view?["history"] ?? [])).textSelection(.enabled)}
                }
            }
            if let selected {
                Section("Prepare "+action+" · "+(selected["title"] as? String ?? "Template")) {
                    TextField("Reason, 1–200 characters",text:$reason).onChange(of:reason){_,_ in discard()}
                    if action=="share_users" {
                        Text("Select 1–25 authorized contacts. Only IDs and existing shared project names are shown. A bounded contact page may omit additional contacts.")
                        ForEach(Array(contacts.enumerated()),id:\.offset){_,person in
                            if let id=person["id"] as? String {
                                let names=(person["groups"] as? [String] ?? []).map{value in groups.first{$0["id"] as? String==value}?["name"] as? String ?? value}.joined(separator:", ")
                                Toggle(id+" · "+(names.isEmpty ? "workspace contact":names),isOn:Binding(get:{recipients.contains(id)},set:{value in
                                    if value && recipients.count<25 {recipients.insert(id)} else {recipients.remove(id)};discard()
                                })).disabled(recipients.count>=25 && !recipients.contains(id))
                            }
                        }
                    }
                    if action=="share_group" {
                        Picker("Existing private project group",selection:$groupID) {
                            Text("Choose a group").tag("")
                            ForEach(Array(groups.enumerated()),id:\.offset){_,group in
                                if let id=group["id"] as? String,let name=group["name"] as? String {Text(name+" · v"+String(describing:group["revision"] ?? "")).tag(id)}
                            }
                        }.onChange(of:groupID){_,_ in discard()}
                        if let group=groups.first(where:{$0["id"] as? String==groupID}) {Text(verbatim:display(group)).textSelection(.enabled)}
                    }
                    if ["share_users","share_group"].contains(action) {
                        TextField("Expiry in ISO UTC, within 30 days",text:$expires).onChange(of:expires){_,_ in discard()}
                    }
                    Button("Prepare exact decision"){prepare()}.disabled(reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
            if let pending {
                Section("Confirm exact governance decision") {
                    Text(verbatim:pending.detail).textSelection(.enabled)
                    Toggle("I confirm this exact source, fingerprint, listing revision, audience, expiry and reason",isOn:$confirmed)
                    Button("Submit confirmed decision"){submit(pending)}.disabled(!confirmed)
                    Button("Discard review"){discard()}
                }
            }
        }.disabled(busy).navigationTitle("Marketplace governance")
        .onDisappear{invalidate()}.onChange(of:workspace){_,_ in invalidate()}.onChange(of:kind){_,_ in invalidate()}
    }
    private func discard(){pending=nil;confirmed=false}
    private func invalidate(){epoch=UUID();view=nil;selected=nil;actor=nil;busy=false;notice="";discard()}
    private func select(_ entry:[String:Any],_ operation:String){selected=entry;action=operation;reason="";recipients=[];groupID="";expires="";discard()}

    private func bound(_ data:Data,_ user:UUID,_ body:[String:Any])throws->[String:Any]{
        guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any],
            result["workspace_id"] as? String==workspace.uuidString.lowercased(),result["actor_id"] as? String==user.uuidString.lowercased(),
            result["kind"] as? String==kind,result["execution_authorized"] as? Bool==false,let admin=result["can_admin"] as? Bool,
            let rows=result["entries"] as? [[String:Any]],rows.count<=30,let groups=result["groups"] as? [[String:Any]],groups.count<=100,
            let contacts=result["recipients"] as? [[String:Any]],contacts.count<=100,let history=result["history"] as? [[String:Any]],history.count<=50,
            result["history_complete"] is Bool,result["recipients_complete"] is Bool else{throw APIError.invalidResponse}
        for row in rows {
            guard let publisher=row["publisher"] as? String,UUID(uuidString:publisher) != nil,let identity=row["source_id"] as? String,UUID(uuidString:identity) != nil,
                row["own"] as? Bool==(publisher==user.uuidString.lowercased()),row["can_manage"] as? Bool==row["own"] as? Bool,
                let revision=row["source_revision"] as? Int,(1...100).contains(revision),digest(row["fingerprint"]),
                !(row["can_moderate"] as? Bool==true && !admin),let listing=row["listing"] as? [String:Any],listing["publisher"] as? String==publisher,
                listing["source_id"] as? String==identity,listing["revision"] is Int,listing["blocked"] is Bool,
                let listedRevision=listing["source_revision"] as? Int,(1...100).contains(listedRevision),digest(listing["fingerprint"]),
                let manifest=row["manifest"] as? [String:Any],manifest["kind"] as? String==kind,manifest["execution_authorized"] as? Bool==false,
                body["source_id"]==nil || (identity==body["source_id"] as? String && publisher==body["publisher"] as? String) else{throw APIError.invalidResponse}
        }
        for group in groups {guard let members=group["members"] as? [String],members.count<=25,members.contains(user.uuidString.lowercased()),
            UUID(uuidString:group["id"] as? String ?? "") != nil,let revision=group["revision"] as? Int,revision>0,digest(group["members_digest"]) else{throw APIError.invalidResponse}}
        for event in history {guard admin || event["publisher"] as? String==user.uuidString.lowercased(),
            body["source_id"]==nil || (event["source_id"] as? String==body["source_id"] as? String && event["publisher"] as? String==body["publisher"] as? String) else{throw APIError.invalidResponse}}
        if let change=body["change"] as? [String:Any] {
            guard result["command_id"] as? String==change["id"] as? String,result["reused"] is Bool,let receipt=result["receipt"] as? [String:Any],
                ["id","action","publisher","source_id","fingerprint"].allSatisfy({receipt[$0] as? String==change[$0] as? String}),
                receipt["source_revision"] as? Int==change["source_revision"] as? Int,
                receipt["listing_revision"] as? Int==(change["listing_revision"] as? Int ?? -1)+1 else{throw APIError.invalidResponse}
        }
        return result
    }
    private func load(_ operation:String,_ start:Int,_ publisher:String?=nil,_ source:String?=nil){
        guard !busy else{return}
        let token=epoch;busy=true;discard()
        Task { @MainActor in
            defer{if token==epoch{busy=false}}
            do {
                let user=try await api.approvalIdentity();guard token==epoch else{return}
                guard actor==nil || actor==user else{throw APIError.denied}
                var body:[String:Any]=["operation":"marketplace_governance","kind":kind,"action":operation,"query":operation=="history" ? "":query,"offset":start]
                if let publisher,let source {body["publisher"]=publisher;body["source_id"]=source}
                let data=try await api.templateCommand(workspace,user,"library",body)
                guard token==epoch,try await api.approvalIdentity()==user else{return}
                view=try bound(data,user,body);actor=user;mode=operation;offset=start;targetPublisher=publisher;targetSource=source;selected=nil
                notice="Current author and administrator scope loaded."
            }catch{if token==epoch{view=nil;selected=nil;notice="Listing unavailable. Refresh before another decision."}}
        }
    }
    private func prepare(){
        guard !busy,let entry=selected,let user=actor,let listing=entry["listing"] as? [String:Any] else{return}
        let clean=reason.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...200).contains(clean.count) else{notice="Enter a reason of 1–200 characters.";return}
        let target=["restrict","restore"].contains(action) ? listing:entry
        let identifier=UUID()
        var change:[String:Any]=["id":identifier.uuidString.lowercased(),"action":action,"publisher":entry["publisher"]!,"source_id":entry["source_id"]!,
            "source_revision":target["source_revision"]!,"fingerprint":target["fingerprint"]!,"listing_revision":listing["revision"]!,"reason":clean,"consent":true]
        if ["publish","share_users","share_group"].contains(action) {
            let group=groups.first{$0["id"] as? String==groupID}
            if action=="share_users" && recipients.isEmpty || action=="share_group" && group==nil {notice="Select the exact displayed audience.";return}
            var expiry:Any=NSNull()
            if action != "publish" {guard let value=ISO8601DateFormatter().date(from:expires) else{notice="Enter a complete ISO UTC expiry within 30 days.";return};expiry=ISO8601DateFormatter().string(from:value)}
            change["recipients"]=action=="share_users" ? recipients.sorted():[]
            change["group_id"]=action=="share_group" ? group!["id"]!:NSNull()
            change["group_revision"]=action=="share_group" ? group!["revision"]!:NSNull()
            change["members_digest"]=action=="share_group" ? group!["members_digest"]!:NSNull()
            change["expires_at"]=expiry
        }
        let body:[String:Any]=["operation":"marketplace_governance","kind":kind,"action":"list","query":"","offset":0,"change":change]
        let token=epoch;busy=true;discard()
        Task { @MainActor in
            defer{if token==epoch{busy=false}}
            do {
                guard try await api.approvalIdentity()==user,token==epoch else{return}
                var source:Any=NSNull()
                if !["restrict","restore"].contains(action) {
                    let data=try await api.templateCommand(workspace,user,"library",["operation":"history","kind":kind,"id":entry["source_id"]!,"offset":0])
                    guard token==epoch,try await api.approvalIdentity()==user else{return}
                    guard let rows=try JSONSerialization.jsonObject(with:data) as? [[String:Any]],!rows.isEmpty,rows.count<=30,
                        rows.allSatisfy({$0["workspace_id"] as? String==workspace.uuidString.lowercased() && $0["actor_id"] as? String==user.uuidString.lowercased() && $0["kind"] as? String==kind && $0["id"] as? String==entry["source_id"] as? String}),
                        rows[0]["revision"] as? Int==entry["source_revision"] as? Int else{throw APIError.invalidResponse}
                    source=rows[0]
                }
                guard token==epoch else{return}
                let detail="Actor "+user.uuidString+" · Workspace "+workspace.uuidString+"\nPrivate group membership changes require renewed sharing. Existing installed copies remain after withdrawal. Administrative restoration grants no publication or execution authority.\n"+
                    display(["command":body,"source":source,"manifest":entry["manifest"]!,"listing":listing])
                pending=MarketplaceDecision(id:identifier,actor:user,command:body,detail:detail);notice="Exact decision prepared. Review the complete source and audience."
            }catch{if token==epoch{discard();notice="Current owned source changed or is unavailable. Read current records before another decision."}}
        }
    }
    private func submit(_ decision:MarketplaceDecision){
        guard !busy,confirmed,pending?.id==decision.id,actor==decision.actor else{return}
        let token=epoch;busy=true;confirmed=false
        Task { @MainActor in
            defer{if token==epoch{busy=false}}
            do {
                guard try await api.approvalIdentity()==decision.actor,token==epoch else{return}
                let data=try await api.templateCommand(workspace,decision.actor,"library",decision.command)
                guard token==epoch,try await api.approvalIdentity()==decision.actor else{return}
                view=try bound(data,decision.actor,decision.command);selected=nil;discard();mode="list";offset=0;targetPublisher=nil;targetSource=nil
                notice="Exact command receipt confirmed. Current listing refreshed; existing installed copies retain their private versions."
            }catch{if token==epoch{view=nil;selected=nil;discard();notice="Decision unconfirmed. Read governance history before another decision; no retry was sent."}}
        }
    }
}

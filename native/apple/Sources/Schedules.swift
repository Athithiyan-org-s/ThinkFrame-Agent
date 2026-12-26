import SwiftUI

struct Schedules: View {
    let api: NativeAPI
    let workspace: UUID
    var version:TemplateRow?=nil
    @State private var submitted=false
    @State private var draft=""
    @State private var notice=""
    @State private var actor:UUID?
    @State private var busy=false
    @State private var items:[Schedule]=[]
    @State private var pending:Command?
    @State private var history:RunPage?

    private struct RunPage:Decodable {
        struct Event:Decodable {
            struct Step:Decodable {
                let ordinal:Int
                let kind,outcome:String
                let state:String?
                let cancel_requested:Bool
                let job_id:UUID?
            }
            let job_id:UUID
            let created_at:String
            let steps:[Step]
        }
        let id,workspace_id,actor_id:UUID
        let before:UUID?
        let more:Bool
        let events:[Event]
    }
    private struct Command:Identifiable {
        let id=UUID()
        let label:String
        let values:[String:Any]
    }
    private struct Schedule:Identifiable {
        let id:UUID
        let title,state,trigger,json:String
        let revision:Int
    }
    var body:some View {
        Form {
            Section("Schedule a local workflow") {
                if let version {
                    if submitted {
                        Text("Check schedules below for the submitted version before creating another schedule.")
                    } else {
                        ScheduleEditor(version:version){ json in
                            draft=json
                            review()
                        }
                    }
                } else {
                Text("Paste a JSON object with title, plan, trigger_kind (interval or webhook), max_runs (1–100) and interval_minutes (15–1440 for intervals). Optional objective_node and objective authorize local inference. Branches may copy earlier outputs. A branch with a local objective parent can set when to complete or partial. Schedules expire after seven days.")
                TextField("Schedule JSON",text:$draft,axis:.vertical).lineLimit(5...20)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Review recurring authorization"){ review() }.disabled(draft.isEmpty || draft.utf8.count>48000)
                }
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice).textSelection(.enabled) }
            }
            Section("Schedules and receipts") {
                Button("Refresh schedules"){ send(["operation":"list"]) }
                ForEach(items){ row in
                    DisclosureGroup(row.title+" · "+row.state){
                        Text(verbatim:row.json).textSelection(.enabled)
                        Button("Show latest runs"){load(row)}
                        if let history, history.id==row.id {
                            if history.events.isEmpty {Text("No retained runs.")}
                            ForEach(history.events,id:\.job_id){ event in
                                Text(event.created_at).bold()
                                ForEach(event.steps,id:\.ordinal){ step in
                                    let name=step.kind=="branch" ? "Branch \(step.ordinal-1)":step.kind
                                    Text(name+" · "+(step.state ?? step.outcome)+(step.cancel_requested ? " · cancellation requested":""))
                                    if let job=step.job_id {Text(job.uuidString).font(.caption).textSelection(.enabled)}
                                }
                            }
                            if history.more, let last=history.events.last {
                                Button("Older runs"){load(row,last.job_id)}
                            }
                        }
                        Button("Stop schedule and outstanding jobs",role:.destructive){ change(row,"halt") }
                        if ["active","paused"].contains(row.state){
                            Button(row.state=="active" ? "Pause":"Resume"){ change(row,row.state=="active" ? "pause":"resume") }
                            Button("Revoke future runs",role:.destructive){ change(row,"revoke") }
                            if row.state=="active" && row.trigger=="webhook" {
                                Button("Trigger once"){ change(row,"trigger") }
                            }
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }.disabled(busy).navigationTitle("Schedules")
        .sheet(item:$pending){ request in
            VStack {
                Text(request.label).bold()
                if request.values["operation"] as? String=="halt" {
                    Text("Permanently stop this schedule and request cancellation of outstanding jobs from every run. Completed results remain.")
                }else{Text("Previously queued jobs remain. Each local objective consumes capacity. Authorized copies may remain after source removal.")}
                ScrollView { Text(verbatim:pretty(request.values)).textSelection(.enabled) }
                Button("Confirm"){ pending=nil;send(request.values) }
                Button("Cancel"){pending=nil}
            }.padding()
        }
    }

    private func pretty(_ data:[String:Any])->String{
        guard let bytes=try? JSONSerialization.data(withJSONObject:data,options:[.sortedKeys,.prettyPrinted]) else {return ""}
        return String(decoding:bytes,as:UTF8.self)
    }

    private func review(){
        let allowed:Set<String>=["title","plan","trigger_kind","interval_minutes","max_runs","objective","objective_node","answer_tool","branches"]
        guard var values=(try? JSONSerialization.jsonObject(with:Data(draft.utf8))) as? [String:Any],
              Set(values.keys).isSubset(of:allowed),values["plan"] is [[String:Any]] else {
            notice="Use a schedule definition without identity, consent or receipt fields.";return
        }
        values["operation"]="create";values["id"]=UUID().uuidString.lowercased();values["consent"]=true
        let adaptive=values["objective"] != nil
        values["objective_consent"]=adaptive
        pending=Command(label:adaptive ? "Authorize recurring tools and local objectives":"Authorize recurring tools",values:values)
    }

    private func change(_ row:Schedule,_ action:String){
        var values:[String:Any]=["operation":action,"id":row.id.uuidString.lowercased()]
        if action=="trigger"{values["event_id"]=UUID().uuidString.lowercased()}
        else{values["revision"]=row.revision}
        if action=="halt" { values["consent"]=true }
        pending=Command(label:action.capitalized+" · "+row.title,values:values)
    }

    private func load(_ row:Schedule,_ before:UUID?=nil){
        guard let user=actor,!busy else{return}
        busy=true;notice="";history=nil
        Task { @MainActor in
            defer{busy=false}
            do {
                var command:[String:Any]=["operation":"history","id":row.id.uuidString.lowercased()]
                command["before"]=before?.uuidString.lowercased()
                let data=try await api.templateCommand(workspace,user,"schedules",command)
                let page=try JSONDecoder().decode(RunPage.self,from:data)
                guard page.workspace_id==workspace,page.actor_id==user,page.id==row.id,page.before==before,
                      page.events.count<=10,!page.more || page.events.count==10,
                      Set(page.events.map(\.job_id)).count==page.events.count,
                      page.events.allSatisfy({$0.job_id != before && (1...8).contains($0.steps.count) && $0.steps.first?.job_id==$0.job_id})
                    else{throw APIError.invalidResponse}
                history=page
            } catch { notice="Run history unavailable. Reload the latest page." }
        }
    }

    private func send(_ values:[String:Any]){
        guard !busy else{return}
        busy=true;notice="";items=[];history=nil
        Task { @MainActor in
            defer{busy=false}
            do {
                let user=try await api.approvalIdentity()
                guard actor==nil || actor==user, version==nil || version?.actor==user else{throw APIError.denied}
                actor=user
                if version != nil && values["operation"] as? String=="create" {submitted=true}
                let data=try await api.templateCommand(workspace,user,"schedules",values)
                let raw=try JSONSerialization.jsonObject(with:data)
                let action=values["operation"] as? String
                let rows:[[String:Any]]
                if action=="list",let list=raw as? [[String:Any]]{rows=list}
                else if action != "list",let row=raw as? [String:Any]{rows=[row]}
                else{throw APIError.invalidResponse}
                guard rows.count<=20 else{throw APIError.invalidResponse}
                var found:[Schedule]=[]
                for row in rows {
                    guard row["workspace_id"] as? String==workspace.uuidString.lowercased(),
                          row["actor_id"] as? String==user.uuidString.lowercased(),
                          let key=row["id"] as? String,let id=UUID(uuidString:key) else{throw APIError.invalidResponse}
                    if action=="trigger" {
                        guard row["kind"] as? String=="workflow_run",row["resource_id"] as? String==key else{throw APIError.invalidResponse}
                        notice="Workflow job "+key;return
                    }
                    guard action=="list" || key==values["id"] as? String,let name=row["title"] as? String,
                          let state=row["state"] as? String,let trigger=row["trigger_kind"] as? String,
                          let revision=row["revision"] as? Int,revision>0 else{throw APIError.invalidResponse}
                    found.append(Schedule(id:id,title:name,state:state,trigger:trigger,json:pretty(row),revision:revision))
                }
                items=found
                if action=="create"{draft=""}
                if found.isEmpty{notice="No schedules."}
            } catch { notice="Unconfirmed. Refresh schedules and jobs before retrying. "+(values["id"] as? String ?? "") }
        }
    }
}


private struct ScheduleEditor:View {
    let version:TemplateRow
    let review:(String)->Void
    @State private var title=""
    @State private var interval=true
    @State private var minutes=60
    @State private var count=1
    @State private var selected=""
    @State private var goal=""
    @State private var tool=""
    @State private var notice=""

    var body:some View {
        let content=(try? JSONSerialization.jsonObject(with:Data(version.content.utf8))) as? [String:Any]
        let nodes=content?["plan"] as? [[String:Any]] ?? []
        let ids=nodes.compactMap{$0["id"] as? String}
        let validGoal=selected.isEmpty || (!goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            goal.utf8.count<=1000 && goal.unicodeScalars.count<=600)
        Text("\(version.title) · v\(version.revision)")
        Text("A separate copy of this exact plan will expire after seven days. Editing or deleting the template does not stop it.")
        TextField("Schedule title",text:$title).onAppear{if title.isEmpty{title=version.title}}
        Picker("Trigger",selection:$interval){
            Text("Interval").tag(true)
            Text("Authenticated webhook").tag(false)
        }
        if interval { Stepper("Every \(minutes) minutes",value:$minutes,in:15...1440,step:15) }
        Stepper("Maximum runs \(count)",value:$count,in:1...100)
        Picker("Use a result for local AI",selection:$selected){
            Text("No local AI").tag("")
            ForEach(ids,id:\.self){ id in Text(id).tag(id) }
        }
        if !selected.isEmpty {
            TextField("Recurring local objective",text:$goal,axis:.vertical)
            Text("Only successful output from \(selected) is included. Use up to 600 characters and 1,000 UTF-8 bytes.")
            if nodes.count<=7 {
                Picker("Process the answer",selection:$tool) {
                    Text("No further tool").tag("")
                    Text("Text statistics").tag("text_stats")
                    Text("SHA-256").tag("sha256")
                }
            }
        }
        Button("Review recurring authorization"){
            var command:[String:Any]=["plan":nodes,"title":title,"trigger_kind":interval ? "interval":"webhook","max_runs":count]
            if interval {command["interval_minutes"]=minutes}
            if !selected.isEmpty {
                command["objective_node"]=selected
                command["objective"]=goal
                if !tool.isEmpty && nodes.count<=7 {command["answer_tool"]=tool}
            }
            guard let data=try? JSONSerialization.data(withJSONObject:command),data.count<=48000 else {
                notice="This plan exceeds the mobile schedule limit.";return
            }
            review(String(decoding:data,as:UTF8.self))
        }.disabled(!validGoal || title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
            title.unicodeScalars.count>120 || !(1...8).contains(nodes.count) || ids.count != nodes.count)
        if !notice.isEmpty {Text(notice)}
    }
}

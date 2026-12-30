import SwiftUI
import CryptoKit

struct NeuralExecutionFacts:Decodable {
    let job_id:UUID
    let processing_state,release_state,publication_state,settlement_state,replacement_state:String
    let cancel_requested,can_cancel,reconciliation_required:Bool
    let attempts,primary_holds,delegated_holds,confirmed_attempts:Int

    func label(job:UUID) -> String {
        guard job_id==job else { return "Independent process release information unavailable." }
        let fields=[("Processing",processing_state),("Release",release_state),("Publication",publication_state),("Settlement",settlement_state)]
        var result=fields.map{$0.0+": "+$0.1.replacingOccurrences(of:"_",with:" ")}.joined(separator:" · ")
        result+=" · \(confirmed_attempts) of \(attempts) attempts confirmed; \(primary_holds) primary and \(delegated_holds) delegated holds retained."
        if reconciliation_required { result+=" Reconciliation required; native release is not inferred." }
        if replacement_state=="blocked" { result+=" Replacement not authorized." }
        if replacement_state=="review_required" { result+=" Fresh exact replacement review available; not an automatic retry." }
        return result
    }
}

private struct NeuralSnapshot:Decodable {
    struct Source:Decodable { let title, mime, object, token:String }
    let sources:[Source]
    let inputs,presets:[String:[String]]
    struct Route:Codable,Hashable {
        let workspace,model,revision,digest,family,device:String
        let memory_mib:Int
        let speech_model,speech_revision,speech_digest,speech_device:String?
    }
    struct Receipt:Decodable {
        let bytes,seed:Int
        let mime,sha256,model_digest,revision,device:String
        let operation,source_sha256,source_token,caption_sha256,caption_source_token:String?
    }
    struct Job:Decodable,Identifiable {
        let id,workspace_id,actor_id:UUID
        let state,expires_at:String
        let seed,attempt:Int
        let route:Route
        let data,error:String?
        let receipt:Receipt?
        let execution:NeuralExecutionFacts?
        let longform:Bool?
        let video_intervals:Bool?
        let streaming_captions:Bool?
    }
    let workspace_id,actor_id:UUID
    let deployments:[Route]
    struct Erased:Decodable,Identifiable {
        let job_id:UUID
        let state:String
        let attempts,primary_holds,delegated_holds,confirmed_attempts:Int
        var id:UUID{job_id}
    }
    let jobs:[Job]
    let erased_history:[Erased]?
}

struct NeuralMedia:View {
    let api:NativeAPI
    let workspace:UUID
    let export:(Data,String)->Void
    let upload:(Data,String)->Void
    @State private var history:NeuralSnapshot?
    @State private var query=""
    @State private var prompt=""
    @State private var source=""
    @State private var captionSource=""
    @State private var seed="0"
    @State private var busy=false
    @State private var replacing:UUID?
    @State private var pending:UUID?
    @State private var notice=""
    @State private var erase:UUID?
    @State private var preview:(PrivateMedia,Data)?
    @State private var requestEpoch=UUID()

    var body:some View {
        Section("Private generation and processing"){
            Text("Video understanding combines sampled frames, a local audio transcript and optional SRT/VTT sidecar captions in one source-bound result. Results expire within 24 hours.")
            Button("Refresh models and jobs"){send("list")}
            TextField("Find prompts, filenames or visual answers",text:$query)
            Button("Search retained results"){send("list",query:query)}
                .disabled(query.isEmpty || query.count>100)
            Text(notice)
            if let current=history {
                if current.deployments.isEmpty { if current.jobs.isEmpty { Text("No matching results or available deployments.") } }
                else {
                    TextField("Question, prompt or speech text",text:$prompt)
                    TextField("Seed",text:$seed)
                    ForEach(current.deployments,id:\.self){ route in
                        DisclosureGroup(route.family+" · "+route.model){
                            Text(route.revision+" · "+route.device+" · "+String(route.memory_mib)+" MiB")
                            Text(route.digest).font(.caption)
                            let accepted=current.inputs[route.family]
                            let choices=current.sources.filter{accepted?.contains($0.mime)==true}
                            if accepted != nil {
                                Text("Private files up to 4 MiB. Video understanding samples frames and transcribes supported audio locally.")
                                Picker("Private upload",selection:$source){
                                    Text("Select a file").tag("")
                                    ForEach(choices,id:\.token){ item in
                                        Text(item.title+" · "+item.mime+" · "+item.object).tag(item.token)
                                    }
                                }
                                if route.family=="video-understanding" {
                                    Picker("Optional subtitle or caption file",selection:$captionSource) {
                                        Text("No sidecar captions").tag("")
                                        ForEach(current.sources.filter{["text/vtt","application/x-subrip"].contains($0.mime)},id:\.token){ item in
                                            Text(item.title+" · "+item.mime).tag(item.token)
                                        }
                                    }
                                }
                            }
                            let candidates=current.jobs.filter{$0.route==route && $0.execution?.replacement_state=="review_required"}
                            Picker("Request identity",selection:$replacing){
                                Text("New independent request").tag(UUID?.none)
                                ForEach(candidates){job in
                                    Text("Fresh exact review of "+job.id.uuidString+" (seed "+String(job.seed)+")").tag(Optional(job.id))
                                }
                            }
                            let reviewed=replacing==nil || candidates.contains{$0.id==replacing}
                            if replacing != nil {Text("Authorize a fresh job with the exact prior inputs, not a retry.")}
                            if let presets=current.presets[route.family] {
                                ForEach(presets,id:\.self) { op in
                                    Button("Apply "+op){send("submit",route:route,preset:op)}
                                        .disabled(!reviewed || pending != nil || !choices.contains{$0.token==source})
                                }
                            } else {
                                Button(accepted != nil ? "Process private upload" : "Authorize this private generation"){send("submit",route:route)}
                                    .disabled(!reviewed || pending != nil || prompt.isEmpty || (accepted != nil && !choices.contains{$0.token==source}))
                            }
                        }
                    }
                }
                if let history=current.erased_history {
                    if !history.isEmpty {
                        Text("Recent erased execution history").font(.headline)
                        ForEach(history){ h in
                            Text(h.job_id.uuidString+" · History erased · "+String(h.confirmed_attempts)+" of "+String(h.attempts)+" releases confirmed; "+String(h.primary_holds)+" primary and "+String(h.delegated_holds)+" delegated holds retained.")
                        }
                    }
                }else{Text("Erased execution history unavailable.")}
                ForEach(current.jobs){ job in
                    DisclosureGroup(job.route.model+" · "+job.state){
                        Text("Seed \(job.seed) · Attempt \(job.attempt) · Expires \(job.expires_at)")
                        Text(job.execution?.label(job:job.id) ?? "Independent process release information unavailable.")
                        if job.longform==true {
                            LongformMedia(api:api,workspace:workspace,actor:job.actor_id,job:job.id,export:export)
                                .id(workspace.uuidString+":"+job.actor_id.uuidString+":"+job.id.uuidString)
                        }
                        if job.streaming_captions==true {
                            StreamingCaptionMedia(api:api,workspace:workspace,actor:job.actor_id,job:job.id,export:export)
                                .id(workspace.uuidString+":"+job.actor_id.uuidString+":"+job.id.uuidString+":streaming")
                        }
                        if job.video_intervals==true {
                            VideoIntervalMedia(api:api,workspace:workspace,actor:job.actor_id,job:job.id,export:export)
                                .id(workspace.uuidString+":"+job.actor_id.uuidString+":"+job.id.uuidString+":video")
                        }
                        if let error=job.error { Text(error) }
                        if let r=job.receipt {
                            if let operation=r.operation {Text(operation)}
                            Text("Output "+r.sha256).font(.caption)
                            if let digest=r.source_sha256 {Text("Input "+digest).font(.caption)}
                            if let token=r.source_token {Text("Source version "+token).font(.caption)}
                            if let digest=r.caption_sha256 {Text("Caption sidecar SHA-256 "+digest).font(.caption)}
                            if let token=r.caption_source_token {Text("Caption sidecar version "+token).font(.caption)}
                            Button("Load private result"){send("read",id:job.id)}
                            if job.state=="succeeded",["speech-caption-srt","speech-caption-vtt"].contains(job.route.family),
                               ["application/x-subrip","text/vtt"].contains(r.mime),
                               let token=r.source_token,let digest=r.source_sha256 {
                                CaptionRevisions(api:api,workspace:workspace,actor:job.actor_id,job:job.id,
                                    generatedDigest:r.sha256,sourceToken:token,sourceDigest:digest,streaming:job.streaming_captions==true,export:export)
                                    .id(workspace.uuidString+":"+job.actor_id.uuidString+":"+job.id.uuidString)
                            }
                        }
                        if ["queued","running"].contains(job.state){
                            Button("Cancel generation"){send("cancel",id:job.id)}.disabled(job.execution?.can_cancel==false)
                        }else if erase==job.id {
                            Button("Confirm erasing prompt and result",role:.destructive){send("erase",id:job.id)}
                        }else{ Button("Erase"){erase=job.id} }
                    }
                }
            }
            if let (row,bytes)=preview {
                Button("Export original"){export(bytes,"thinkframe."+row.suffix)}
                if ["txt","vtt","srt"].contains(row.suffix) {
                    Text(String(decoding:bytes,as:UTF8.self)).textSelection(.enabled)
                } else {
                    MediaDraft(api:api,row:row,generated:bytes,export:export,upload:upload).id(row.path)
                }
                Button("Close result"){preview=nil}
            }
        }.disabled(busy).onDisappear{invalidate()}.onChange(of:workspace){_ in invalidate()}
    }

    private func invalidate(){
        requestEpoch=UUID();preview=nil;history=nil;busy=false;pending=nil;erase=nil;notice=""
        query="";prompt="";source="";captionSource="";seed="0";replacing=nil
    }

    private func send(_ action:String,id:UUID?=nil,route:NeuralSnapshot.Route?=nil,preset:String?=nil,query:String?=nil){
        guard !busy else{return}
        let epoch=requestEpoch
        busy=true;preview=nil;erase=nil
        let value=preset ?? prompt,number=preset == nil ? Int(seed) : 0
        let replacement=replacing
        Task { @MainActor in
            defer{if requestEpoch==epoch{busy=false}}
            do{
                let actor=try await api.approvalIdentity()
                guard requestEpoch==epoch,!Task.isCancelled else{return}
                guard history==nil || history?.actor_id==actor else{throw APIError.denied}
                var command:[String:Any]=["operation":"neural_media","action":action,"consent":["submit","erase"].contains(action)]
                if let query {command["query"]=query}
                var key=id
                if let route {
                    guard let number,(0...2147483647).contains(number),pending==nil else{throw APIError.invalidResponse}
                    if let replacement {
                        guard history?.jobs.contains(where:{$0.id==replacement && $0.route==route && $0.execution?.replacement_state=="review_required"})==true else {throw APIError.denied}
                        command["replaces"]=replacement.uuidString.lowercased()
                    }
                    key=UUID();pending=key
                    if history?.inputs[route.family] != nil {command["source"]=source}
                    if route.family=="video-understanding" && !captionSource.isEmpty {command["caption_source"]=captionSource}
                    command["prompt"]=value;command["seed"]=number
                    command["route"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(route))
                }
                if let key{command["id"]=key.uuidString.lowercased()}
                let data=try await api.templateCommand(workspace,actor,"workflow",command)
                let result=try JSONDecoder().decode(NeuralSnapshot.self,from:data)
                guard requestEpoch==epoch,!Task.isCancelled else{return}
                guard try await api.approvalIdentity()==actor else{throw APIError.denied}
                guard requestEpoch==epoch,!Task.isCancelled else{return}
                guard result.workspace_id==workspace,result.actor_id==actor,result.jobs.count<=20,
                      result.deployments.allSatisfy({UUID(uuidString:$0.workspace)==workspace}),
                      result.jobs.allSatisfy({$0.workspace_id==workspace && $0.actor_id==actor}) else{throw APIError.denied}
                if action=="read" {
                    guard let job=result.jobs.first,result.jobs.count==1,job.id==key,job.state=="succeeded",
                          let r=job.receipt,r.model_digest==job.route.digest,r.seed==job.seed,r.device==job.route.device,
                          r.revision==job.route.revision,let encoded=job.data,let bytes=Data(base64Encoded:encoded),
                          (44...524288).contains(bytes.count),bytes.count==r.bytes,
                          SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==r.sha256,
                          let ext=["audio/wav":"wav","image/png":"png","video/mp4":"mp4","text/plain":"txt","text/vtt":"vtt","application/x-subrip":"srt"][r.mime] else{throw APIError.invalidResponse}
                    let path=[workspace,actor,job.id].map{$0.uuidString.lowercased()}.joined(separator:"/")+"."+ext
                    preview=(PrivateMedia(workspace_id:workspace,actor_id:actor,path:path,title:job.route.model),bytes)
                    notice="Digest checked. Private result available."
                }else{
                    if let route {
                        guard result.jobs.first?.id==key,result.jobs.first?.route==route,result.jobs.first?.seed==number else{throw APIError.invalidResponse}
                    }
                    history=result;pending=nil;replacing=nil
                    notice=action=="submit" ? "Queued. Refresh for progress." : "History refreshed."
                }
            }catch{ if requestEpoch==epoch{notice="Action unconfirmed. Refresh before retrying."} }
        }
    }
}

import SwiftUI
import CryptoKit

private struct StreamingCaptionSnapshot:Decodable {
    struct Attempt:Decodable,Identifiable {
        let id:UUID
        let attempt,fence:Int
        let state,started_at,process_release:String
        let finished_at,sha256:String?
        let elapsed_ms,bytes:Int?
    }
    struct Chunk:Decodable,Identifiable {
        let ordinal,start_sample,end_sample,input_bytes:Int
        let input_sha256,state:String
        let attempts:[Attempt]
        var id:Int{ordinal}
    }
    struct Export:Decodable {
        let ordinal,bytes:Int
        let checkpoint_sha256,source_token,source_sha256,format,mime,sha256,data,filename:String
    }
    let workspace_id,actor_id,job_id,root_id:UUID
    let schema,graph_node,graph_digest,grant_digest,source_token,source_sha256,state,origin,timing,expires_at,deadline:String
    let source_current:Bool
    let source_bytes,sample_rate,channels,sample_width,frame_count,duration_ms,chunk_count,completed_count,completion_seconds:Int
    let chunks:[Chunk]
    let export:Export?

    func validate(workspace:UUID,actor:UUID,job:UUID)throws {
        let digest={ (value:String)->Bool in value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil }
        guard schema=="thinkframe.streaming-captions.v2",workspace_id==workspace,actor_id==actor,job_id==job,origin=="generated",timing=="ctc_source_sample_offsets",
              ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(state),
              graph_node.range(of:"^[a-z][a-z0-9_-]{0,15}$",options:.regularExpression) != nil,
              digest(graph_digest),digest(grant_digest),digest(source_token),digest(source_sha256),(8000...48000).contains(sample_rate),
              (44...33554432).contains(source_bytes),(1...2).contains(channels),(1...4).contains(sample_width),
              frame_count>20*sample_rate,frame_count<=600*sample_rate,duration_ms==frame_count*1000/sample_rate,
              (2...30).contains(chunk_count),(60...3060).contains(completion_seconds),completion_seconds>=chunk_count*100+60,
              let end=captionTimestamp(deadline),let expiry=captionTimestamp(expires_at),end<=expiry,
              chunks.count==chunk_count,completed_count==chunks.filter({$0.state=="completed"}).count,
              state != "succeeded" || completed_count==chunk_count else {throw APIError.invalidResponse}
        let maximumFrames=min(20*sample_rate,(4194304-44)/(channels*sample_width))
        guard chunk_count==(frame_count+maximumFrames-1)/maximumFrames else{throw APIError.invalidResponse}
        for (index,chunk) in chunks.enumerated() {
            guard chunk.start_sample>=0,chunk.end_sample<=frame_count,chunk.end_sample>chunk.start_sample else{throw APIError.invalidResponse}
            let pcmBytes=(chunk.end_sample-chunk.start_sample)*channels*sample_width
            guard chunk.ordinal==index+1,chunk.start_sample==index*frame_count/chunk_count,chunk.end_sample==(index+1)*frame_count/chunk_count,
                  chunk.end_sample>chunk.start_sample,chunk.end_sample-chunk.start_sample<=maximumFrames,chunk.input_bytes==44+pcmBytes+(pcmBytes & 1),
                  (44...4194304).contains(chunk.input_bytes),digest(chunk.input_sha256),
                  ["pending","running","completed","interrupted","exhausted"].contains(chunk.state),chunk.attempts.count<=1,
                  Set(chunk.attempts.map(\.id)).count==chunk.attempts.count,
                  chunk.attempts.filter({$0.state=="published"}).count<=1,
                  (chunk.state=="completed")==chunk.attempts.contains(where:{$0.state=="published"}) else{throw APIError.invalidResponse}
            for (attemptIndex,attempt) in chunk.attempts.enumerated() {
                guard attempt.attempt==1 && attemptIndex==0,(1...9007199254740991).contains(attempt.fence),
                      ["started","published","interrupted"].contains(attempt.state),
                      ["confirmed","unconfirmed"].contains(attempt.process_release),captionTimestamp(attempt.started_at) != nil,
                      attempt.finished_at.map({captionTimestamp($0) != nil}) ?? true,
                      attempt.elapsed_ms.map({(0...100000).contains($0)}) ?? true,
                      (attempt.sha256==nil)==(attempt.bytes==nil),
                      (attempt.state=="published")==((attempt.sha256 != nil) && (attempt.bytes != nil)) else{throw APIError.invalidResponse}
                if attempt.state=="published" {
                    guard let sha=attempt.sha256,digest(sha),let bytes=attempt.bytes,(44...16384).contains(bytes),
                          attempt.finished_at != nil,attempt.elapsed_ms != nil,attempt.process_release=="confirmed" else{throw APIError.invalidResponse}
                }
            }
        }
        if let export {
            guard source_current,(1...chunk_count).contains(export.ordinal),export.source_token==source_token,export.source_sha256==source_sha256,
                  ["srt","vtt"].contains(export.format),export.mime==(export.format=="srt" ? "application/x-subrip" : "text/vtt"),
                  export.filename=="thinkframe-caption-part-"+job.uuidString.lowercased()+"-\(export.ordinal)."+export.format,
                  digest(export.sha256),digest(export.checkpoint_sha256),(44...16384).contains(export.bytes),export.data.count<=21848,
                  chunks[export.ordinal-1].attempts.contains(where:{$0.state=="published" && $0.sha256==export.checkpoint_sha256})
            else{throw APIError.invalidResponse}
        }
    }
    func sameSource(_ other:StreamingCaptionSnapshot)->Bool {
        root_id==other.root_id && graph_node==other.graph_node && graph_digest==other.graph_digest && grant_digest==other.grant_digest &&
        source_bytes==other.source_bytes && channels==other.channels && sample_width==other.sample_width &&
        completion_seconds==other.completion_seconds && deadline==other.deadline && expires_at==other.expires_at &&
        source_token==other.source_token && source_sha256==other.source_sha256 && sample_rate==other.sample_rate &&
        frame_count==other.frame_count && chunk_count==other.chunk_count && chunks.enumerated().allSatisfy{index,chunk in
            index<other.chunks.count && chunk.ordinal==other.chunks[index].ordinal && chunk.start_sample==other.chunks[index].start_sample &&
            chunk.end_sample==other.chunks[index].end_sample && chunk.input_bytes==other.chunks[index].input_bytes && chunk.input_sha256==other.chunks[index].input_sha256
        }
    }
}

struct StreamingCaptionMedia:View {
    let api:NativeAPI
    let workspace,actor,job:UUID
    let export:(Data,String)->Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot:StreamingCaptionSnapshot?
    @State private var output:(Data,String,String,String)?
    @State private var notice=""
    @State private var busy=false
    @State private var epoch=UUID()
    var body:some View {
        DisclosureGroup("Streaming PCM caption progress and partial exports") {
            Text("Independently reviewed private WAV/AIFF PCM over 20 seconds and up to 10 minutes, within 32 MiB. At most 30 source ranges each contain no more than 20 seconds and 4 MiB of normalized PCM. Each range has one fenced attempt; partial publication does not establish parent success.")
            Button("Read durable chunk progress"){Task{await send()}}
            Text(notice)
            if let current=snapshot {
                Text("Parent state: "+current.state+" · Published chunks \(current.completed_count)/\(current.chunk_count) · Expires "+current.expires_at)
                Text("Reviewed completion window: \(current.completion_seconds) seconds · Deadline "+current.deadline+" · Private source \(current.source_bytes) bytes · \(current.channels) channels · \(current.sample_width) bytes per sample")
                Text("Source: \(current.frame_count) samples at \(current.sample_rate) Hz · Duration \(current.duration_ms) ms. Generated CTC timing uses decoded source sample offsets; subtitle alignment is not independently verified.")
                if !current.source_current {Text("Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.")}
                DisclosureGroup("Exact graph and source identity") {
                    Text("Job "+current.job_id.uuidString+" · Root "+current.root_id.uuidString+" · Node "+current.graph_node).textSelection(.enabled)
                    Text("Grant "+current.grant_digest).textSelection(.enabled)
                    Text("Graph "+current.graph_digest+" · Source version "+current.source_token+" · Source SHA-256 "+current.source_sha256).textSelection(.enabled)
                }
                ForEach(current.chunks){chunk in
                    Text("Chunk \(chunk.ordinal) · "+chunk.state).font(.headline)
                    Text("Immutable sample range [\(chunk.start_sample), \(chunk.end_sample)) · Source interval \(chunk.start_sample*1000/current.sample_rate)–\(chunk.end_sample*1000/current.sample_rate) ms")
                    Text("Normalized PCM \(chunk.input_bytes) bytes · Input SHA-256 "+chunk.input_sha256).textSelection(.enabled)
                    if chunk.attempts.isEmpty{Text("No chunk attempt has been admitted.")}
                    ForEach(chunk.attempts){attempt in
                        DisclosureGroup("Attempt \(attempt.attempt) · "+attempt.state+" · fence \(attempt.fence)") {
                            Text(attempt.id.uuidString+" · Started "+attempt.started_at+" · Finished "+(attempt.finished_at ?? "Not reported")).textSelection(.enabled)
                            Text("Observed wall time: "+(attempt.elapsed_ms.map{String($0)+" ms"} ?? "Not reported")+". This is not measured CPU utilization.")
                            Text("Process release: "+attempt.process_release+(attempt.process_release=="unconfirmed" ? ". Processing resource holds remain unresolved." : ". Child process release is confirmed."))
                            Text("Published bytes: "+(attempt.bytes.map{String($0)} ?? "Not published")+" · Checkpoint "+(attempt.sha256 ?? "Not published")).textSelection(.enabled)
                        }
                    }
                    if current.source_current && chunk.state=="completed" {
                        Button("Prepare private SRT for chunk \(chunk.ordinal)"){Task{await send(chunk.ordinal,"srt")}}
                        Button("Prepare private WebVTT for chunk \(chunk.ordinal)"){Task{await send(chunk.ordinal,"vtt")}}
                    }
                }
                Text("Use parent job controls to cancel remaining work or erase retained outputs. The final artifact requires parent success. Published partials retain their source access and retention boundaries.")
            }
            if let (bytes,filename,caption,receipt)=output {
                Text("Verified checkpoint and converted export: "+receipt).textSelection(.enabled)
                Text(caption).textSelection(.enabled)
                Button("Save "+filename){export(bytes,filename)}
                Button("Close partial export"){output=nil}
            }
        }.disabled(busy).onDisappear{clear()}.onChange(of:workspace){_,_ in clear()}.onChange(of:actor){_,_ in clear()}.onChange(of:job){_,_ in clear()}
            .onChange(of:scenePhase){_,phase in if phase != .active{clear()}}
    }
    private func clear(){epoch=UUID();snapshot=nil;output=nil;busy=false;notice=""}
    @MainActor private func send(_ ordinal:Int?=nil,_ format:String?=nil)async {
        guard !busy else{return}
        let previous=snapshot,token=epoch
        let checkpoint=ordinal.flatMap{number in previous?.chunks.first{$0.ordinal==number}?.attempts.first{$0.state=="published"}?.sha256}
        if ordinal != nil && (previous?.source_current != true || checkpoint==nil || format==nil){return}
        busy=true;output=nil
        defer{if token==epoch{busy=false}}
        do {
            guard try await api.approvalIdentity()==actor,token==epoch else{throw APIError.denied}
            var body:[String:Any]=["operation":"streaming_captions","job_id":job.uuidString.lowercased(),"action":ordinal==nil ? "read" : "export","consent":false]
            if let ordinal,let format{body["chunk"]=ordinal;body["format"]=format}
            let data=try await api.templateCommand(workspace,actor,"workflow",body)
            guard token==epoch,try await api.approvalIdentity()==actor else{return}
            let result=try JSONDecoder().decode(StreamingCaptionSnapshot.self,from:data)
            try result.validate(workspace:workspace,actor:actor,job:job)
            if let previous {guard previous.sameSource(result) else{throw APIError.invalidResponse}}
            var prepared:(Data,String,String,String)?
            if let ordinal {
                guard let artifact=result.export,artifact.ordinal==ordinal,artifact.format==format,artifact.checkpoint_sha256==checkpoint,
                      let bytes=Data(base64Encoded:artifact.data),bytes.count==artifact.bytes,bytes.base64EncodedString()==artifact.data,
                      SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==artifact.sha256,
                      let caption=String(data:bytes,encoding:.utf8) else{throw APIError.invalidResponse}
                prepared=(bytes,artifact.filename,caption,artifact.checkpoint_sha256+" · "+artifact.sha256)
            }else if result.export != nil{throw APIError.invalidResponse}
            guard token==epoch else{return}
            snapshot=result;output=prepared
            notice=ordinal==nil ? "Current parent state and durable checkpoints loaded." : "Private partial export verified against its checkpoint and converted output receipt."
        }catch{if token==epoch{snapshot=nil;output=nil;notice="Progress or export unavailable for this source and session. Read current jobs before continuing."}}
    }
}

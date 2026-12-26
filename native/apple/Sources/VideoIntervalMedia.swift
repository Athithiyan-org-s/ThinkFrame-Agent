import SwiftUI
import CryptoKit

private struct VideoIntervalSnapshot:Decodable {
    struct Attempt:Decodable,Identifiable {
        let id:UUID
        let attempt,fence:Int
        let state,started_at,process_release:String
        let finished_at,sha256:String?
        let elapsed_ms,bytes:Int?
    }
    struct Evidence:Decodable {
        let frame_count,audio_sample_count,cue_count:Int
        let first_pts_ms,last_pts_ms,audio_start_sample,audio_end_sample:Int?
        let audio_state:String
        let complete:Bool
    }
    struct Interval:Decodable,Identifiable {
        let ordinal,start_ms,end_ms:Int
        let state:String
        let attempts:[Attempt]
        let evidence:Evidence?
        var id:Int{ordinal}
    }
    struct Export:Decodable {
        let ordinal,bytes:Int
        let checkpoint_sha256,source_token,source_sha256,mime,sha256,data,filename:String
    }
    let workspace_id,actor_id,job_id,root_id:UUID
    let graph_node,graph_digest,source_token,source_sha256,state,coverage,understanding,expires_at:String
    let source_current,full_source_duration_known,continuous_comprehension:Bool
    let window_start_ms,window_end_ms,interval_ms,interval_count,completed_count:Int
    let intervals:[Interval]
    let export:Export?

    func validate(workspace:UUID,actor:UUID,job:UUID)throws {
        let digest={(value:String)->Bool in value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}
        guard workspace_id==workspace,actor_id==actor,job_id==job,coverage=="bounded_source_pts_window",understanding=="sampled_frames_with_ctc_audio",
            !full_source_duration_known,!continuous_comprehension,window_start_ms==0,window_end_ms==120000,interval_ms==20000,interval_count==6,
            intervals.count==6,completed_count==intervals.filter({$0.state=="completed"}).count,
            ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(state),
            graph_node.range(of:"^[a-z][a-z0-9_-]{0,15}$",options:.regularExpression) != nil,
            digest(graph_digest),digest(source_token),digest(source_sha256),
            state != "succeeded" || completed_count==6 && intervals.allSatisfy({$0.evidence?.complete==true}) else{throw APIError.invalidResponse}
        for (index,interval) in intervals.enumerated() {
            let published=interval.attempts.contains{$0.state=="published"}
            guard interval.ordinal==index+1,interval.start_ms==index*20000,interval.end_ms==(index+1)*20000,
                ["pending","running","completed","interrupted","exhausted"].contains(interval.state),interval.attempts.count<=1,
                (interval.state=="completed")==published,(interval.evidence != nil)==published else{throw APIError.invalidResponse}
            for attempt in interval.attempts {
                guard attempt.attempt==1,(1...9007199254740991).contains(attempt.fence),["started","published","interrupted"].contains(attempt.state),
                    ["confirmed","unconfirmed"].contains(attempt.process_release),attempt.elapsed_ms.map({(0...300000).contains($0)}) ?? true,
                    (attempt.sha256==nil)==(attempt.bytes==nil),(attempt.state=="published")==((attempt.sha256 != nil) && (attempt.bytes != nil)) else{throw APIError.invalidResponse}
                if attempt.state=="published" {guard let sha=attempt.sha256,digest(sha),let bytes=attempt.bytes,(44...16384).contains(bytes),
                    attempt.finished_at != nil,attempt.elapsed_ms != nil,attempt.process_release=="confirmed" else{throw APIError.invalidResponse}}
            }
            if let evidence=interval.evidence {
                guard (0...6).contains(evidence.frame_count),(0...320000).contains(evidence.audio_sample_count),(0...128).contains(evidence.cue_count),
                    ["timed","empty","short","untranscribed"].contains(evidence.audio_state),evidence.complete==["timed","empty"].contains(evidence.audio_state) else{throw APIError.invalidResponse}
                if evidence.frame_count==0 {guard evidence.first_pts_ms==nil,evidence.last_pts_ms==nil else{throw APIError.invalidResponse}}
                else {guard let first=evidence.first_pts_ms,let last=evidence.last_pts_ms,first>=interval.start_ms,last<interval.end_ms,last-first>=(evidence.frame_count-1)*4000 else{throw APIError.invalidResponse}}
                if evidence.audio_state=="empty" {guard evidence.audio_sample_count==0,evidence.audio_start_sample==nil,evidence.audio_end_sample==nil,evidence.cue_count==0 else{throw APIError.invalidResponse}}
                else {guard let start=evidence.audio_start_sample,let end=evidence.audio_end_sample,start>=0,end<=1920000,
                    start*1000>=interval.start_ms*16000,end*1000<=interval.end_ms*16000,end>start,end-start==evidence.audio_sample_count else{throw APIError.invalidResponse}}
                guard evidence.audio_state=="timed" ? evidence.audio_sample_count>=4000 && evidence.cue_count>0 : evidence.cue_count==0 else{throw APIError.invalidResponse}
                guard evidence.audio_state != "short" || evidence.audio_sample_count<4000,
                    evidence.audio_state != "untranscribed" || evidence.audio_sample_count>=4000 else{throw APIError.invalidResponse}
            }
        }
        if let export {
            guard source_current,(1...6).contains(export.ordinal),export.source_token==source_token,export.source_sha256==source_sha256,
                export.mime=="text/plain",export.sha256==export.checkpoint_sha256,digest(export.sha256),(44...8192).contains(export.bytes),export.data.count<=10924,
                export.filename=="thinkframe-video-part-"+job.uuidString.lowercased()+"-\(export.ordinal).txt",
                intervals[export.ordinal-1].attempts.contains(where:{$0.state=="published" && $0.sha256==export.checkpoint_sha256}) else{throw APIError.invalidResponse}
        }
    }
    func sameSource(_ other:VideoIntervalSnapshot)->Bool {
        root_id==other.root_id && graph_node==other.graph_node && graph_digest==other.graph_digest && source_token==other.source_token &&
        source_sha256==other.source_sha256 && expires_at==other.expires_at && intervals.enumerated().allSatisfy{index,entry in
            index<other.intervals.count && entry.ordinal==other.intervals[index].ordinal && entry.start_ms==other.intervals[index].start_ms && entry.end_ms==other.intervals[index].end_ms
        }
    }
}

struct VideoIntervalMedia:View {
    let api:NativeAPI
    let workspace,actor,job:UUID
    let export:(Data,String)->Void
    @State private var snapshot:VideoIntervalSnapshot?
    @State private var output:(Data,String,String,String)?
    @State private var notice=""
    @State private var busy=false
    @State private var epoch=UUID()
    var body:some View {
        DisclosureGroup("Sampled video interval progress and private exports") {
            Text("This independently reviewed operation covers a fixed source presentation-time window from 0–120 seconds in six adjacent intervals. It samples up to six frames per interval and retains measured extracted audio clocks with generated CTC evidence. Full-file duration is unknown. These observations do not establish continuous video comprehension.")
            Button("Read durable interval progress"){Task{await send()}}
            Text(notice)
            if let current=snapshot {
                Text("Parent state: "+current.state+" · Published intervals \(current.completed_count)/6 · Expires "+current.expires_at+". Published partials do not establish parent success.")
                if !current.source_current {Text("Source access is no longer current. Checkpoint metadata remains visible; private exports are unavailable.")}
                DisclosureGroup("Exact graph and source identity") {
                    Text("Job "+current.job_id.uuidString+" · Root "+current.root_id.uuidString+" · Node "+current.graph_node).textSelection(.enabled)
                    Text("Graph "+current.graph_digest+" · Source version "+current.source_token+" · Source SHA-256 "+current.source_sha256).textSelection(.enabled)
                }
                ForEach(current.intervals){interval in
                    Text("Interval \(interval.ordinal) · "+interval.state).font(.headline)
                    Text("Immutable source PTS range [\(interval.start_ms), \(interval.end_ms)) ms")
                    if let evidence=interval.evidence {
                        Text("Observed frames: \(evidence.frame_count). First PTS: "+(evidence.first_pts_ms.map{String($0)+" ms"} ?? "not observed")+"; last PTS: "+(evidence.last_pts_ms.map{String($0)+" ms"} ?? "not observed"))
                        Text("Audio state: "+evidence.audio_state+" · \(evidence.audio_sample_count) decoded samples at 16000 Hz · Generated cues \(evidence.cue_count)")
                        if let start=evidence.audio_start_sample,let end=evidence.audio_end_sample {Text("Source sample range: [\(start), \(end))")}
                        else {Text("Source sample range unavailable")}
                        Text(evidence.complete ? "This interval satisfies its bounded evidence contract." : "This checkpoint remains partial. Short or untranscribed audio cannot establish complete parent success.")
                        Text("CTC timing is relative to measured extracted PCM; subtitle alignment is not independently verified.")
                    }else{Text("No interval evidence has been published.")}
                    if interval.attempts.isEmpty {Text("No interval attempt has been admitted.")}
                    ForEach(interval.attempts){attempt in
                        DisclosureGroup("Attempt \(attempt.attempt) · "+attempt.state+" · fence \(attempt.fence)") {
                            Text(attempt.id.uuidString+" · Started "+attempt.started_at+" · Finished "+(attempt.finished_at ?? "Not reported")).textSelection(.enabled)
                            Text("Observed elapsed wall time: "+(attempt.elapsed_ms.map{String($0)+" ms"} ?? "not reported")+". This does not measure CPU utilization.")
                            Text("Process release: "+attempt.process_release+(attempt.process_release=="unconfirmed" ? ". Processing resource holds remain unresolved.":". Child process release is confirmed."))
                            Text("Checkpoint "+(attempt.sha256 ?? "Not published")+" · Bytes "+(attempt.bytes.map{String($0)} ?? "Not published")).textSelection(.enabled)
                        }
                    }
                    if current.source_current && interval.state=="completed" {Button("Prepare private text for interval \(interval.ordinal)"){Task{await send(interval.ordinal)}}}
                }
                Text("Use parent job controls to cancel remaining work or erase retained outputs. Final private text requires parent success. Video interval evidence is not an editable caption track.")
            }
            if let (bytes,name,evidence,receipt)=output {
                Text("Exact checkpoint SHA-256 "+receipt).textSelection(.enabled);Text(evidence).textSelection(.enabled)
                Button("Save "+name){export(bytes,name)}
                Button("Close private export"){output=nil}
            }
        }.disabled(busy).onDisappear{clear()}.onChange(of:workspace){_,_ in clear()}.onChange(of:actor){_,_ in clear()}.onChange(of:job){_,_ in clear()}
    }
    private func clear(){epoch=UUID();snapshot=nil;output=nil;busy=false;notice=""}
    @MainActor private func send(_ ordinal:Int?=nil)async {
        guard !busy else{return}
        let previous=snapshot,token=epoch
        let checkpoint=ordinal.flatMap{number in previous?.intervals.first{$0.ordinal==number}?.attempts.first{$0.state=="published"}?.sha256}
        if ordinal != nil && (previous?.source_current != true || checkpoint==nil){return}
        busy=true;output=nil;defer{if token==epoch{busy=false}}
        do {
            guard try await api.approvalIdentity()==actor,token==epoch else{throw APIError.denied}
            var body:[String:Any]=["operation":"video_intervals","job_id":job.uuidString.lowercased(),"action":ordinal==nil ? "read":"export","consent":false]
            if let ordinal {body["interval"]=ordinal}
            let data=try await api.templateCommand(workspace,actor,"workflow",body)
            guard token==epoch,try await api.approvalIdentity()==actor else{return}
            let result=try JSONDecoder().decode(VideoIntervalSnapshot.self,from:data)
            try result.validate(workspace:workspace,actor:actor,job:job)
            if let previous {guard previous.sameSource(result) else{throw APIError.invalidResponse}}
            var prepared:(Data,String,String,String)?
            if let ordinal {
                guard let artifact=result.export,artifact.ordinal==ordinal,artifact.checkpoint_sha256==checkpoint,
                    let bytes=Data(base64Encoded:artifact.data),bytes.count==artifact.bytes,bytes.base64EncodedString()==artifact.data,
                    SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==artifact.sha256,
                    let evidence=String(data:bytes,encoding:.utf8) else{throw APIError.invalidResponse}
                prepared=(bytes,artifact.filename,evidence,artifact.sha256)
            }else if result.export != nil{throw APIError.invalidResponse}
            guard token==epoch else{return}
            snapshot=result;output=prepared;notice=ordinal==nil ? "Current parent state and durable interval progress loaded.":"Private interval text verified against the exact published checkpoint."
        }catch{if token==epoch{snapshot=nil;output=nil;notice="Interval progress or export unavailable for this source and session. Read current parent jobs before continuing."}}
    }
}

import SwiftUI

private struct CaptionCandidates:Decodable {
    let workspace_id,actor_id,job_id,source_object:UUID
    let source_version,source_token,source_sha256,generated_sha256,head_sha256,expires_at:String
    let version,head_revision:Int
    let limits:CaptionLimits
    let candidates:[CaptionGeneration]
}
private struct CaptionGenerationReview:Decodable {
    let workspace_id,actor_id,job_id,request_id:UUID
    let expected_version,expected_head_revision:Int
    let expected_sha256,generated_sha256,expires_at,decision_digest:String
    let candidate:CaptionGeneration
    let limits:CaptionLimits
    let cues:[CaptionHistory.Cue]
    let preview:CaptionHistory.Artifact
}
private struct CaptionAdoption:Decodable {
    struct Receipt:Decodable {
        let request_id,candidate_job_id:UUID
        let decision_digest,sha256,created_at:String
        let revision:Int
        let available:Bool
    }
    let workspace_id,actor_id,job_id:UUID
    let adoption:Receipt
    let captions:CaptionHistory
}

struct CaptionRegeneration:View {
    let api:NativeAPI
    let workspace,actor,job:UUID
    let generatedDigest,sourceToken,sourceDigest:String
    let streaming:Bool
    let enabled:Bool
    let onBusy:(Bool)->Void
    let adopted:(CaptionHistory)->Void
    let uncertain:()->Void
    let export:(Data,String)->Void
    @State private var candidates:CaptionCandidates?
    @State private var review:CaptionGenerationReview?
    @State private var receipt:CaptionAdoption.Receipt?
    @State private var preview:Data?
    @State private var confirmed=false
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()
    @State private var task:Task<Void,Never>?
    @State private var cuePage=0
    private var binding:String {[workspace.uuidString,actor.uuidString,job.uuidString,generatedDigest,sourceToken,sourceDigest,String(streaming)].joined(separator:":")}

    var body:some View {
        DisclosureGroup("Review independently regenerated caption tracks") {
            Text("Regeneration requires a separately authorized media job for this exact private source version. Adoption uses an independently released caption artifact and measured timing. It never runs a model or verifies subtitle alignment.")
            Button("Find retained same-source caption jobs"){send("candidates")}
            Text(notice).textSelection(.enabled)
            if let candidates {
                Text("Target history version \(candidates.version) · Head revision \(candidates.head_revision) · Retention "+candidates.expires_at)
                Text("Private source "+candidates.source_object.uuidString+" · Version "+candidates.source_version).textSelection(.enabled)
                if candidates.candidates.isEmpty {Text("No eligible independently completed caption job is retained for this source. Create and review a separate caption operation through the existing media controls, then return here.")}
                ForEach(candidates.candidates,id:\.job_id){candidate in
                    DisclosureGroup("Generated job "+candidate.job_id.uuidString) {generationEvidence(candidate)}
                    Button("Review this exact generated track"){send("review",candidate:candidate)}
                        .disabled(candidates.version>=63 || (captionTimestamp(candidate.expires_at) ?? .distantPast)<=Date())
                }
                if candidates.version>=63 {Text("The shared edit and adoption limit has been reached. Remaining added caption history can still be erased.")}
            }
            if let review {
                Text("Exact generated-track adoption review").font(.headline)
                generationEvidence(review.candidate)
                Text("Actor "+actor.uuidString+" · Workspace "+workspace.uuidString+" · Target job "+job.uuidString).font(.caption).textSelection(.enabled)
                Text("Expected version \(review.expected_version) · Head revision \(review.expected_head_revision) · Head SHA-256 "+review.expected_sha256).font(.caption).textSelection(.enabled)
                Text("Request "+review.request_id.uuidString+" · Review expires "+review.expires_at).font(.caption)
                Text("Exact decision digest "+review.decision_digest).font(.caption).textSelection(.enabled)
                Text("Destination caption profile v\(review.limits.version): \(review.limits.max_cues) cues, \(review.limits.max_bytes) bytes, source clock through \(review.limits.duration_ms) ms.")
                Text("Cues \(cuePage*32+1)–\(min((cuePage+1)*32,review.cues.count)) of \(review.cues.count). Approval binds the complete reviewed track.")
                HStack {
                    Button("Previous cues"){cuePage-=1}.disabled(cuePage==0)
                    Button("Next cues"){cuePage+=1}.disabled((cuePage+1)*32>=review.cues.count)
                }
                ForEach(Array(review.cues.dropFirst(cuePage*32).prefix(32))){cue in
                    Text("Cue \(cue.ordinal) · Measured \(cue.start_ms)–\(cue.end_ms) ms").font(.caption)
                    Text(verbatim:cue.text).textSelection(.enabled)
                }
                if let preview {Button("Export reviewed private "+review.preview.format.uppercased()){export(preview,review.preview.filename)}}
                Toggle("Adopt this exact released track, source version, timing and receipt as a new immutable revision. This does not authorize inference",isOn:$confirmed)
                Button("Adopt reviewed generated track"){send("adopt")}
                    .disabled(!confirmed || (captionTimestamp(review.expires_at) ?? .distantPast)<=Date())
                Button("Discard adoption review"){self.review=nil;preview=nil;confirmed=false}
            }
            if let receipt {
                DisclosureGroup("Immutable adoption receipt") {
                    Text("Request "+receipt.request_id.uuidString+" · Candidate job "+receipt.candidate_job_id.uuidString)
                    Text("Accepted revision \(receipt.revision) · "+receipt.created_at)
                    Text("Artifact SHA-256 "+receipt.sha256).textSelection(.enabled)
                    Text("Decision digest "+receipt.decision_digest).textSelection(.enabled)
                    Text(receipt.available ? "The accepted track remains available in the current history." : "The accepted track is now erased or unavailable. This does not undo its immutable acceptance receipt.")
                }
            }
        }.disabled(!enabled || busy).onDisappear{invalidate()}.onChange(of:binding){_,_ in invalidate()}
    }

    @ViewBuilder private func generationEvidence(_ candidate:CaptionGeneration)->some View {
        Text("Model "+candidate.model+" · Revision "+candidate.model_revision+" · Device "+candidate.device)
        Text("Registered artifact SHA-256 "+candidate.model_digest).font(.caption).textSelection(.enabled)
        Text("Source object "+candidate.source_object.uuidString+" · Version "+candidate.source_version).font(.caption).textSelection(.enabled)
        Text("Source token "+candidate.source_token+" · Source SHA-256 "+candidate.source_sha256).font(.caption).textSelection(.enabled)
        Text("Generated "+candidate.format.uppercased()+" · \(candidate.bytes) bytes · SHA-256 "+candidate.sha256).font(.caption).textSelection(.enabled)
        Text("Authenticated generation receipt "+candidate.receipt_digest).font(.caption).textSelection(.enabled)
        Text("Language "+(candidate.language.map{$0+" (model reported)"} ?? "Unspecified"))
        Text("Created "+candidate.created_at+" · Expires "+candidate.expires_at).font(.caption)
    }

    private func invalidate(){task?.cancel();task=nil;epoch=UUID();candidates=nil;review=nil;receipt=nil;preview=nil;confirmed=false;busy=false;cuePage=0;onBusy(false)}
    private func send(_ action:String,candidate:CaptionGeneration?=nil){
        guard !busy,enabled else{return}
        let baseline=candidates,exact=review,requestID=action=="review" ? UUID():review?.request_id
        if action=="review" {guard let baseline,baseline.version<63,candidate != nil else{return}}
        if action=="adopt" {guard confirmed,let exact,(captionTimestamp(exact.expires_at) ?? .distantPast)>Date() else{return}}
        let token=epoch
        busy=true;onBusy(true);confirmed=false;preview=nil;notice="Reading independently released caption evidence…"
        if action != "adopt" {review=nil;receipt=nil}
        task=Task { @MainActor in
            defer{if epoch==token{busy=false;task=nil;onBusy(false)}}
            do {
                guard try await api.approvalIdentity()==actor,epoch==token,!Task.isCancelled else{throw APIError.denied}
                var command:[String:Any]=["operation":"caption_regeneration","action":action,"job_id":job.uuidString.lowercased(),"consent":action=="adopt"]
                if action != "candidates" {
                    guard let requestID,let chosen=action=="review" ? candidate:exact?.candidate,
                          let version=action=="review" ? baseline?.version:exact?.expected_version,
                          let sha=action=="review" ? baseline?.head_sha256:exact?.expected_sha256 else{throw APIError.invalidResponse}
                    command["request_id"]=requestID.uuidString.lowercased();command["candidate_job_id"]=chosen.job_id.uuidString.lowercased()
                    command["expected_version"]=version;command["expected_sha256"]=sha
                }
                if action=="adopt" {command["decision_digest"]=exact?.decision_digest}
                let raw=try await api.templateCommand(workspace,actor,"workflow",command)
                guard epoch==token,!Task.isCancelled,try await api.approvalIdentity()==actor else{throw APIError.denied}
                guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                if action=="candidates" {
                    let value=try JSONDecoder().decode(CaptionCandidates.self,from:raw)
                    try value.limits.validate(streaming:streaming)
                    guard value.workspace_id==workspace,value.actor_id==actor,value.job_id==job,
                          value.source_token==sourceToken,value.source_sha256==sourceDigest,value.generated_sha256==generatedDigest,
                          (0...64).contains(value.version),(0...63).contains(value.head_revision),value.head_revision<=value.version,
                          captionDigest(value.head_sha256),captionTimestamp(value.expires_at) != nil,
                          (1...256).contains(value.source_version.utf8.count),value.source_version.utf8.allSatisfy({(32...126).contains($0)}),
                          value.candidates.count<=20,Set(value.candidates.map(\.job_id)).count==value.candidates.count else{throw APIError.invalidResponse}
                    for row in value.candidates {
                        try row.validate(limits:value.limits)
                        guard row.job_id != job,row.source_object==value.source_object,row.source_version==value.source_version,
                              row.source_token==sourceToken,row.source_sha256==sourceDigest else{throw APIError.invalidResponse}
                    }
                    candidates=value;notice="Retained independently completed caption jobs loaded. No inference was requested."
                }else if action=="review" {
                    let value=try JSONDecoder().decode(CaptionGenerationReview.self,from:raw)
                    try value.limits.validate(streaming:streaming)
                    try value.candidate.validate(limits:value.limits)
                    try value.limits.validate(cues:value.cues)
                    guard let candidate,let baseline,let requestID,value.workspace_id==workspace,value.actor_id==actor,value.job_id==job,value.request_id==requestID,
                          value.request_id != job,value.request_id != candidate.job_id,value.candidate==candidate,value.generated_sha256==generatedDigest,
                          value.expected_version==baseline.version,value.expected_head_revision==baseline.head_revision,value.expected_sha256==baseline.head_sha256,
                          value.candidate.source_token==sourceToken,value.candidate.source_sha256==sourceDigest,captionDigest(value.decision_digest),
                          let expiry=captionTimestamp(value.expires_at),expiry>Date(),expiry<=(captionTimestamp(candidate.expires_at) ?? .distantPast),
                          value.preview.sha256==candidate.sha256,value.preview.bytes==candidate.bytes,value.preview.format==candidate.format,
                          value.limits==baseline.limits else{throw APIError.invalidResponse}
                    preview=try value.preview.verifiedBytes(job:candidate.job_id,revision:0,limits:value.limits);review=value;cuePage=0
                    notice="Exact generated track and authenticated artifact loaded. Review the real source timing and model receipt before adoption."
                }else {
                    let value=try JSONDecoder().decode(CaptionAdoption.self,from:raw)
                    try value.captions.validate(workspace:workspace,actor:actor,job:job,generated:generatedDigest,sourceToken:sourceToken,sourceDigest:sourceDigest,streaming:streaming)
                    let accepted=value.adoption,retained=value.captions.history.first{$0.revision==accepted.revision}
                    guard let exact,value.workspace_id==workspace,value.actor_id==actor,value.job_id==job,value.captions.limits==exact.limits,
                          accepted.request_id==exact.request_id,accepted.decision_digest==exact.decision_digest,accepted.candidate_job_id==exact.candidate.job_id,
                          accepted.sha256==exact.candidate.sha256,accepted.revision==exact.expected_version+1,(1...63).contains(accepted.revision),
                          captionTimestamp(accepted.created_at) != nil,accepted.available==(retained?.available ?? false),
                          retained.map({$0.origin=="generated" && $0.sha256==accepted.sha256 && $0.generation?.job_id==accepted.candidate_job_id}) ?? true
                    else{throw APIError.invalidResponse}
                    receipt=accepted;review=nil;candidates=nil;adopted(value.captions)
                    notice=accepted.available ? "Immutable adoption receipt confirmed. The caption panel shows the current server head, which may have advanced after this acceptance." :
                        "Adoption receipt confirmed; the accepted track is now erased or unavailable. Current retained history is shown in the caption panel."
                }
            }catch{if epoch==token{review=nil;preview=nil;candidates=nil;if action=="adopt"{uncertain()}
                notice=action=="adopt" ? "Adoption outcome unconfirmed. Read current metadata and reload candidates before another exact review. No retry or inference was sent." :
                    "The source, candidate receipt, head or retention changed. Reload candidates before reviewing again. No caption change or inference was requested."
            }}
        }
    }
}

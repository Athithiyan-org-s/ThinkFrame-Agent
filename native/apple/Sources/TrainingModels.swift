import Foundation
import CoreFoundation
import CryptoKit

func trainingTime(_ value:String)->Date? {
    let parser=ISO8601DateFormatter();parser.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    if let date=parser.date(from:value){return date}
    parser.formatOptions=[.withInternetDateTime];return parser.date(from:value)
}
private func trainingSHA(_ value:String)->Bool {value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}
private func trainingString(_ value:String)->String {
    var result="\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 34:result+="\\\""
        case 92:result+="\\\\"
        case 8:result+="\\b"
        case 9:result+="\\t"
        case 10:result+="\\n"
        case 12:result+="\\f"
        case 13:result+="\\r"
        case 0...31:result+=String(format:"\\u%04x",scalar.value)
        default:result+=String(scalar)
        }
    }
    return result+"\""
}
private func trainingCanonical(_ value:Any)throws->String {
    if value is NSNull{return "null"}
    if let value=value as? String{return trainingString(value)}
    if let value=value as? NSNumber {
        if CFGetTypeID(value)==CFBooleanGetTypeID(){return value.boolValue ? "true":"false"}
        let number=value.doubleValue
        guard number.isFinite,abs(number)<=9007199254740991,number.rounded()==number else{throw APIError.invalidResponse}
        return String(value.int64Value)
    }
    if let value=value as? [Any]{return "["+(try value.map(trainingCanonical)).joined(separator:",")+"]"}
    if let value=value as? [String:Any]{return "{"+(try value.keys.sorted().map{trainingString($0)+":"+(try trainingCanonical(value[$0]!))}).joined(separator:",")+"}"}
    throw APIError.invalidResponse
}
private func trainingFingerprint(_ value:Any?)throws->String {
    guard let value else{throw APIError.invalidResponse}
    let encoded=try trainingCanonical(value)
    return SHA256.hash(data:Data(encoded.utf8)).map{String(format:"%02x",$0)}.joined()
}
func trainingJSON<T:Encodable>(_ value:T)->String {
    let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
    return (try? encoder.encode(value)).map{String(decoding:$0,as:UTF8.self)} ?? "Unavailable"
}

struct TrainingProfile:Codable,Identifiable {
    struct Runtime:Codable {let torch,transformers,safetensors:String}
    let schema:String
    let id,workspace_id,actor_id:UUID
    let model_id,model_revision,model_manifest_sha256,dataset_sha256,dataset_manifest_sha256:String
    let resume_manifest_sha256:String?
    let mode:String
    let labels,epochs,batch_size,max_steps,max_seconds:Int
    let last_blocks:Int?
    let save_resume_state:Bool
    let device:String
    let memory_mib,storage_bytes,retention_hours:Int
    let runtime:Runtime
    let expires_at,review_reference:String
    let approved_for_training:Bool
    func validate(workspace:UUID,actor:UUID)throws {
        guard schema=="thinkframe.training-profile.v1",workspace_id==workspace,actor_id==actor,approved_for_training,
              model_id.range(of:"^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$",options:.regularExpression) != nil,
              model_revision.range(of:"^[A-Za-z0-9._-]{1,80}$",options:.regularExpression) != nil,
              [model_manifest_sha256,dataset_sha256,dataset_manifest_sha256].allSatisfy(trainingSHA),
              resume_manifest_sha256.map(trainingSHA) ?? true,["classification","causal-lm"].contains(mode),
              (2...32).contains(labels),(1...3).contains(epochs),(1...8).contains(batch_size),(1...15000).contains(max_steps),
              (30...7200).contains(max_seconds),last_blocks.map({(1...8).contains($0)}) ?? true,
              device.range(of:"^(cpu|GPU-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$",options:.regularExpression) != nil,
              device != "GPU-00000000-0000-0000-0000-000000000000",(512...32768).contains(memory_mib),
              (1048576...34359738368).contains(storage_bytes),(24...168).contains(retention_hours),
              ["2.9.1","2.9.1+cpu","2.9.1+cu128"].contains(runtime.torch),runtime.transformers=="4.57.1",runtime.safetensors=="0.6.2",
              expires_at.range(of:"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$",options:.regularExpression) != nil,
              trainingTime(expires_at) != nil,(1...200).contains(review_reference.count),
              review_reference.unicodeScalars.allSatisfy({$0.value>=32 && $0.value != 127}) else{throw APIError.invalidResponse}
    }
}
struct TrainingReview:Codable {
    struct Route:Codable {let mode,profile_sha256,registry_sha256,artifact_digest,device:String;let workspace_id,actor_id:UUID}
    let schema:String
    let job_id,workspace_id,actor_id:UUID
    let profile_sha256,registry_sha256:String
    let profile:TrainingProfile
    let route:Route
    let policy_revision:Int?
    let execution_authorized:Bool
    let decision_digest:String
}
struct TrainingReceipt:Codable {
    struct Checkpoint:Codable,Identifiable {let epoch,steps:Int;let manifest_sha256:String;let resumable:Bool;var id:Int{epoch}}
    let schema:String
    let job_id:UUID
    let fence:Int
    let workspace_id,actor_id:UUID
    let profile_sha256,registry_sha256,device,outcome,started_at,finished_at:String
    let elapsed_ms,child_cpu_ms:Int
    let storage_bytes:Int?
    let process_reaped:Bool
    let training_manifest_sha256:String?
    let checkpoints:[Checkpoint]
    let activated:Bool
}
struct TrainingJob:Codable,Identifiable {
    struct Interval:Codable,Identifiable {
        let fence:Int
        let device_class,started,reserved_until:String
        let closed,outcome:String?
        let reserved_time_ms:Int?
        var id:Int{fence}
    }
    let id,workspace_id,actor_id:UUID
    let state:String
    let attempt,fence:Int
    let dispatch_fence:Int?
    let created_at,deadline:String
    let cancel_requested:Bool
    let error_code:String?
    let profile_sha256,registry_sha256:String
    let profile:TrainingProfile?
    let receipt:TrainingReceipt?
    let receipt_digest:String?
    let retained_until:String
    let erase_requested_at,erased_at:String?
    enum Review:String,Decodable {case awaiting_review,approved,paused,expired,dispatched,closed}
    let platform_review:Review?
    let release_unconfirmed,activated:Bool
    let compute_intervals:[Interval]
}
struct TrainingReport:Decodable {
    struct Offer:Decodable,Identifiable {
        let profile:TrainingProfile
        let profile_sha256,registry_sha256,observed_at:String
        let capacity_available,execution_authorized:Bool
        var id:String{profile_sha256}
    }
    let schema:String
    let workspace_id,actor_id:UUID
    let action:String
    let command_id:UUID?
    let profile_sha256,decision_digest:String?
    let reused:Bool
    let review:TrainingReview?
    let profiles:[Offer]
    let jobs:[TrainingJob]
    let activated:Bool
    let policy_mapping:[String]

    static func confirmed(_ data:Data,workspace:UUID,actor:UUID,command:[String:Any])throws->TrainingReport {
        let result=try JSONDecoder().decode(TrainingReport.self,from:data)
        guard let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],let action=command["action"] as? String,
              result.schema=="thinkframe.training.v1",result.workspace_id==workspace,result.actor_id==actor,result.action==action,
              result.command_id==((command["id"] as? String).flatMap(UUID.init(uuidString:))),
              result.profile_sha256==command["profile_sha256"] as? String,result.decision_digest==command["decision_digest"] as? String,
              !result.activated,(!result.reused || action=="submit"),
              result.policy_mapping==["local_inference","cpu_compute_or_gpu_compute","workspace_job_and_time_limits"],
              result.profiles.count<=16,result.jobs.count<=30,Set(result.profiles.map(\.profile_sha256)).count==result.profiles.count,
              Set(result.profiles.map{ $0.profile.id }).count==result.profiles.count,Set(result.jobs.map(\.id)).count==result.jobs.count,
              let rawProfiles=raw["profiles"] as? [[String:Any]],let rawJobs=raw["jobs"] as? [[String:Any]],
              rawProfiles.count==result.profiles.count,rawJobs.count==result.jobs.count else{throw APIError.invalidResponse}
        for (index,offer) in result.profiles.enumerated(){
            try offer.profile.validate(workspace:workspace,actor:actor)
            guard !offer.execution_authorized,trainingSHA(offer.registry_sha256),let observed=trainingTime(offer.observed_at),
                  let expiry=trainingTime(offer.profile.expires_at),observed<expiry,
                  try trainingFingerprint(rawProfiles[index]["profile"])==offer.profile_sha256 else{throw APIError.invalidResponse}
        }
        for (index,job) in result.jobs.enumerated(){
            guard job.workspace_id==workspace,job.actor_id==actor,!job.activated,["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(job.state),
                  (0...2).contains(job.attempt),(0...9007199254740991).contains(job.fence),job.dispatch_fence.map({$0>0 && $0==job.fence}) ?? true,
                  !job.release_unconfirmed || (job.dispatch_fence != nil && job.receipt==nil),job.state != "queued" || job.dispatch_fence==nil,
                  job.erased_at==nil || (job.erase_requested_at != nil && job.profile==nil && job.receipt==nil),
                  job.error_code.map({$0.range(of:"^[A-Z][A-Z0-9_]{0,63}$",options:.regularExpression) != nil}) ?? true,
                  [job.profile_sha256,job.registry_sha256].allSatisfy(trainingSHA),job.receipt_digest.map(trainingSHA) ?? true,
                  let created=trainingTime(job.created_at),let deadline=trainingTime(job.deadline),let retention=trainingTime(job.retained_until),
                  deadline>=created,retention>=deadline,job.erase_requested_at.map({trainingTime($0) != nil}) ?? true,job.erased_at.map({trainingTime($0) != nil}) ?? true,
                  job.compute_intervals.count<=2,Set(job.compute_intervals.map(\.fence)).count==job.compute_intervals.count else{throw APIError.invalidResponse}
            if let profile=job.profile {
                try profile.validate(workspace:workspace,actor:actor)
                guard try trainingFingerprint(rawJobs[index]["profile"])==job.profile_sha256 else{throw APIError.invalidResponse}
            }
            for allocation in job.compute_intervals {
                guard allocation.fence>0,allocation.fence<=job.fence,["cpu","cuda"].contains(allocation.device_class),
                      let started=trainingTime(allocation.started),let reserved=trainingTime(allocation.reserved_until),started>=created,reserved>=started,
                      allocation.closed.map({trainingTime($0).map{$0>=started && $0<=reserved} ?? false}) ?? true,
                      allocation.reserved_time_ms.map({(0...9007199254740991).contains($0)}) ?? true,
                      allocation.outcome.map({["interrupted","succeeded","failed","cancelled","reconciliation_required"].contains($0)}) ?? true,
                      job.profile.map({allocation.device_class==($0.device=="cpu" ? "cpu":"cuda")}) ?? true else{throw APIError.invalidResponse}
            }
            if let receipt=job.receipt {
                guard let profile=job.profile,receipt.schema=="thinkframe.training-receipt.v1",receipt.job_id==job.id,
                      receipt.workspace_id==workspace,receipt.actor_id==actor,receipt.fence==job.dispatch_fence,receipt.device==profile.device,
                      receipt.profile_sha256==job.profile_sha256,receipt.registry_sha256==job.registry_sha256,receipt.process_reaped,!receipt.activated,
                      !["queued","running","reconciliation_required"].contains(job.state),!job.release_unconfirmed,
                      ["succeeded","failed","interrupted","cancelled","storage_limit","deadline_exceeded","not_started"].contains(receipt.outcome),
                      let started=trainingTime(receipt.started_at),let finished=trainingTime(receipt.finished_at),finished>=started,
                      (0...7260000).contains(receipt.elapsed_ms),(0...58080000).contains(receipt.child_cpu_ms),
                      receipt.storage_bytes.map({(0...34376515584).contains($0)}) ?? true,
                      (receipt.outcome=="succeeded")==((receipt.training_manifest_sha256) != nil),receipt.training_manifest_sha256.map(trainingSHA) ?? true,
                      job.state != "succeeded" || receipt.outcome=="succeeded",
                      receipt.outcome != "succeeded" || (receipt.storage_bytes.map({$0<=profile.storage_bytes}) ?? false) && finished<=deadline,
                      receipt.checkpoints.count<=3,Set(receipt.checkpoints.map(\.epoch)).count==receipt.checkpoints.count,
                      receipt.checkpoints.allSatisfy({(1...profile.epochs).contains($0.epoch) && (1...profile.max_steps).contains($0.steps) && trainingSHA($0.manifest_sha256)}),
                      try trainingFingerprint(rawJobs[index]["receipt"])==job.receipt_digest else{throw APIError.invalidResponse}
            }
        }
        if let review=result.review {
            try review.profile.validate(workspace:workspace,actor:actor)
            guard var rawReview=raw["review"] as? [String:Any] else{throw APIError.invalidResponse}
            rawReview.removeValue(forKey:"decision_digest")
            guard ["review","submit"].contains(action),review.schema=="thinkframe.training-review.v1",review.job_id==result.command_id,
                  review.workspace_id==workspace,review.actor_id==actor,review.profile_sha256==result.profile_sha256,
                  trainingSHA(review.registry_sha256),!review.execution_authorized,review.policy_revision.map({(1...2147483647).contains($0)}) ?? true,
                  review.route.mode=="training",review.route.workspace_id==workspace,review.route.actor_id==actor,
                  review.route.profile_sha256==review.profile_sha256,review.route.registry_sha256==review.registry_sha256,
                  review.route.artifact_digest==review.profile.model_manifest_sha256,review.route.device==review.profile.device,
                  try trainingFingerprint(rawReview["profile"])==review.profile_sha256,
                  try trainingFingerprint(rawReview)==review.decision_digest,action != "submit" || review.decision_digest==result.decision_digest else{throw APIError.invalidResponse}
        }else if action=="review" {throw APIError.invalidResponse}
        if ["submit","read","cancel","erase"].contains(action){guard result.jobs.count==1,result.jobs[0].id==result.command_id else{throw APIError.invalidResponse}}
        if action=="submit" {guard result.jobs[0].profile_sha256==result.profile_sha256,result.review.map({$0.registry_sha256==result.jobs[0].registry_sha256}) ?? true else{throw APIError.invalidResponse}}
        return result
    }
}

import Foundation
import CryptoKit

func captionTimestamp(_ value:String)->Date? {
    let parser=ISO8601DateFormatter();parser.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    if let result=parser.date(from:value){return result}
    parser.formatOptions=[.withInternetDateTime];return parser.date(from:value)
}
func captionDigest(_ value:String)->Bool {value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}
func captionOrigin(_ revision:CaptionHistory.Revision)->String {
    revision.origin=="user_edited" ? "User-edited text":revision.revision==0 ? "Generated original":"Adopted generated track"
}

struct CaptionLimits:Decodable,Equatable {
    let version,max_cues,max_bytes,duration_ms:Int
    func validate(streaming:Bool)throws {
        guard version==(streaming ? 2:1),max_cues==(streaming ? 2048:128),max_bytes==(streaming ? 262144:16384),
              ((streaming ? 20000:1)...(streaming ? 600000:120000)).contains(duration_ms) else{throw APIError.invalidResponse}
    }
    func validate(cues:[CaptionHistory.Cue])throws {
        guard (1...max_cues).contains(cues.count),cues.enumerated().allSatisfy({index,cue in
            cue.ordinal==index+1 && cue.start_ms>=0 && cue.end_ms>cue.start_ms && cue.end_ms<=duration_ms &&
            (index==0 || cue.start_ms>=cues[index-1].end_ms) && !cue.text.isEmpty && cue.text.utf8.count<=384
        }) else{throw APIError.invalidResponse}
    }
}

struct CaptionGeneration:Decodable,Equatable {
    let job_id,source_object:UUID
    let source_version,source_token,source_sha256,sha256,receipt_digest,model,model_revision,model_digest,device,format:String
    let bytes:Int
    let language:String?
    let created_at,expires_at:String
    func validate(limits:CaptionLimits) throws {
        guard (1...256).contains(source_version.utf8.count),source_version.utf8.allSatisfy({(32...126).contains($0)}),
              [source_token,source_sha256,sha256,receipt_digest,model_digest].allSatisfy(captionDigest),
              model.range(of:"^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$",options:.regularExpression) != nil,
              model_revision.range(of:"^[A-Za-z0-9._-]{1,80}$",options:.regularExpression) != nil,
              device.range(of:"^(cpu|GPU-[a-f0-9-]{36})$",options:.regularExpression) != nil,
              ["srt","vtt"].contains(format),(44...limits.max_bytes).contains(bytes),
              language.map({$0.range(of:"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$",options:.regularExpression) != nil}) ?? true,
              let created=captionTimestamp(created_at),let expiry=captionTimestamp(expires_at),created<expiry
        else{throw APIError.invalidResponse}
    }
}

struct CaptionHistory:Decodable {
    struct Cue:Decodable,Identifiable,Equatable {
        let ordinal,start_ms,end_ms:Int
        let text:String
        var id:Int {ordinal}
    }
    struct Revision:Decodable,Identifiable {
        let revision,bytes,timing_revision:Int
        let sha256,mime,origin,language_origin,created_at:String
        let language:String?
        let generation:CaptionGeneration?
        let available:Bool
        let erased_at:String?
        let cues:[Cue]?
        var id:Int {revision}
        func sameSummary(_ other:Revision)->Bool {
            revision==other.revision && bytes==other.bytes && timing_revision==other.timing_revision && sha256==other.sha256 &&
                mime==other.mime && origin==other.origin && language_origin==other.language_origin && created_at==other.created_at &&
                language==other.language && generation==other.generation && available==other.available && erased_at==other.erased_at
        }
        func validate(limits:CaptionLimits) throws {
            guard (0...64).contains(revision),(0...63).contains(timing_revision),captionDigest(sha256),
                  ["application/x-subrip","text/vtt"].contains(mime),["generated","user_edited"].contains(origin),
                  language.map({$0.range(of:"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$",options:.regularExpression) != nil}) ?? true,
                  language_origin==(language==nil ? "unspecified":origin=="generated" ? "model_reported":"user_supplied"),
                  captionTimestamp(created_at) != nil,available==(erased_at==nil),
                  (available ? (44...limits.max_bytes).contains(bytes):bytes==0),
                  erased_at.map({captionTimestamp($0) != nil}) ?? true else {throw APIError.invalidResponse}
            if let generation {try generation.validate(limits:limits)}
            if revision==0 {
                guard origin=="generated",timing_revision==0,generation==nil,available else{throw APIError.invalidResponse}
            }else if origin=="generated" {
                guard timing_revision==revision,let generation,sha256==generation.sha256,
                      mime==(generation.format=="srt" ? "application/x-subrip":"text/vtt"),language==generation.language,
                      !available || bytes==generation.bytes else{throw APIError.invalidResponse}
            }else {
                guard (timing_revision==0 && generation==nil) || (timing_revision>0 && timing_revision<revision && generation != nil) else{throw APIError.invalidResponse}
            }
        }
    }
    struct Artifact:Decodable {
        let format,mime,sha256,data,filename:String
        let bytes:Int
        func verifiedBytes(job:UUID,revision:Int,limits:CaptionLimits)throws->Data {
            guard ["srt","vtt"].contains(format),mime==(format=="srt" ? "application/x-subrip":"text/vtt"),
                  (44...limits.max_bytes).contains(bytes),captionDigest(sha256),data.utf8.count<=((limits.max_bytes+2)/3)*4,
                  filename=="thinkframe-captions-"+job.uuidString.lowercased()+"-r"+String(revision)+"."+format,
                  let decoded=Data(base64Encoded:data),decoded.count==bytes,decoded.base64EncodedString()==data,
                  SHA256.hash(data:decoded).map({String(format:"%02x",$0)}).joined()==sha256 else{throw APIError.invalidResponse}
            return decoded
        }
    }
    let workspace_id,actor_id,job_id:UUID
    let source_token,source_sha256,generated_sha256,expires_at,head_sha256:String
    let version,head_revision:Int
    let limits:CaptionLimits
    let history:[Revision]
    let selected:Revision?
    let export:Artifact?

    func validate(workspace:UUID,actor:UUID,job:UUID,generated:String,sourceToken:String,sourceDigest:String,streaming:Bool=false)throws {
        try limits.validate(streaming:streaming)
        guard workspace_id==workspace,actor_id==actor,job_id==job,source_token==sourceToken,source_sha256==sourceDigest,generated_sha256==generated,
              [source_token,source_sha256,generated_sha256,head_sha256].allSatisfy(captionDigest),captionTimestamp(expires_at) != nil,
              (0...64).contains(version),(0...version).contains(head_revision),(1...65).contains(history.count),
              history.first?.revision==0,history.first?.sha256==generated,history.last?.revision==head_revision,history.last?.sha256==head_sha256,
              history.enumerated().allSatisfy({index,row in row.revision<=version && (index==0 || row.revision>history[index-1].revision)})
        else{throw APIError.invalidResponse}
        for row in history {
            try row.validate(limits:limits)
            if let generation=row.generation {
                guard generation.job_id != job,generation.source_token==sourceToken,generation.source_sha256==sourceDigest else{throw APIError.invalidResponse}
            }
        }
        if let selected {
            try selected.validate(limits:limits)
            guard selected.available,let cues=selected.cues,history.contains(where:{$0.sameSummary(selected)}),let export else{throw APIError.invalidResponse}
            try limits.validate(cues:cues)
            _=try export.verifiedBytes(job:job,revision:selected.revision,limits:limits)
        }else if export != nil {throw APIError.invalidResponse}
    }
}

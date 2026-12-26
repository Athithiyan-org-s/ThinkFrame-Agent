import Foundation
import CryptoKit

private struct KnowledgeInstant:Comparable {
    let seconds:Int64
    let nanos:Int
    static func <(left:Self,right:Self)->Bool {left.seconds==right.seconds ? left.nanos<right.nanos:left.seconds<right.seconds}
}
private func knowledgeInstant(_ value:String)->KnowledgeInstant? {
    guard let expression=try? NSRegularExpression(pattern:"^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.([0-9]{1,9}))?(Z|[+-][0-9]{2}:[0-9]{2})$"),
          let match=expression.firstMatch(in:value,range:NSRange(value.startIndex...,in:value)),
          let baseRange=Range(match.range(at:1),in:value),let zoneRange=Range(match.range(at:3),in:value) else{return nil}
    let parser=ISO8601DateFormatter();parser.formatOptions=[.withInternetDateTime]
    guard let base=parser.date(from:String(value[baseRange])+String(value[zoneRange])) else{return nil}
    let fraction=Range(match.range(at:2),in:value).map{String(value[$0])} ?? ""
    guard let nanos=Int(fraction+String(repeating:"0",count:9-fraction.count)) else{return nil}
    return KnowledgeInstant(seconds:Int64(base.timeIntervalSince1970.rounded()),nanos:nanos)
}
func knowledgeLifecycleTime(_ value:String)->Date? {
    knowledgeInstant(value).map{Date(timeIntervalSince1970:Double($0.seconds)+Double($0.nanos)/1000000000)}
}
private func knowledgeSHA(_ value:String)->Bool {value.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}
private func knowledgeSameTime(_ left:String,_ right:String)->Bool {
    guard let left=knowledgeInstant(left),let right=knowledgeInstant(right) else{return false};return left==right
}
func knowledgeLifecycleJSON<T:Encodable>(_ value:T)->String {
    let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
    return (try? encoder.encode(value)).map{String(decoding:$0,as:UTF8.self)} ?? "Unavailable"
}
struct KnowledgeLifecycleCursor:Codable,Equatable {
    let created_at,source_kind:String
    let source_id:UUID
    var payload:[String:Any] {["created_at":created_at,"source_kind":source_kind,"source_id":source_id.uuidString.lowercased()]}
    fileprivate func precedes(_ other:Self)->Bool {
        guard let left=knowledgeInstant(created_at),let right=knowledgeInstant(other.created_at) else{return false}
        if left != right{return left<right}
        if source_kind != other.source_kind{return source_kind<other.source_kind}
        return source_id.uuidString.lowercased()<other.source_id.uuidString.lowercased()
    }
    fileprivate func samePosition(_ other:Self)->Bool {
        knowledgeSameTime(created_at,other.created_at)&&source_kind==other.source_kind&&source_id==other.source_id
    }
}
struct KnowledgeLifecycleSource:Codable,Identifiable {
    let source_kind:String
    let source_id,workspace_id,author_id:UUID
    let source_digest:String
    let lifecycle_revision:Int
    let label,visibility:String
    let media_type:String?
    let created_at,expires_at,retention_ceiling,state:String
    let editable:Bool
    let chunk_count:Int
    var id:String {source_kind+source_id.uuidString}
    var cursor:KnowledgeLifecycleCursor {.init(created_at:created_at,source_kind:source_kind,source_id:source_id)}
    var target:[String:Any] {["source_kind":source_kind,"source_id":source_id.uuidString.lowercased()]}
    fileprivate func validate(_ workspace:UUID)throws {
        guard workspace_id==workspace,["document","memory"].contains(source_kind),knowledgeSHA(source_digest),
              (1...2147483647).contains(lifecycle_revision),(1...160).contains(label.unicodeScalars.count),
              ["private","workspace"].contains(visibility),["live","expired"].contains(state),(0...512).contains(chunk_count),
              let created=knowledgeInstant(created_at),let expiry=knowledgeInstant(expires_at),let ceiling=knowledgeInstant(retention_ceiling),
              created<expiry,ceiling.seconds==created.seconds+90*86400,ceiling.nanos==created.nanos,
              source_kind=="document" ? ["text/plain","text/markdown"].contains(media_type ?? "") : media_type==nil&&chunk_count==0 else{throw APIError.invalidResponse}
    }
}
struct KnowledgeExactCitation:Codable {
    let document_id,workspace_id,author_id:UUID
    let revision:String
    let ordinal,start_character,end_character:Int
    let content,content_digest,title,visibility,created_at,expires_at:String
}
struct KnowledgeLifecycleReceipt:Codable,Identifiable {
    let schema:String
    let command_id,workspace_id,actor_id:UUID
    let action,source_kind:String
    let source_id:UUID
    let source_digest:String
    let previous_revision,revision:Int
    let previous_expires_at:String
    let expires_at:String?
    let payload_erased,historical_copies_retained:Bool
    let created_at:String
    var id:UUID {command_id}
    fileprivate func validate(_ workspace:UUID,_ actor:UUID)throws {
        guard schema=="thinkframe.knowledge-lifecycle-receipt.v1",workspace_id==workspace,actor_id==actor,
              ["retention","forget"].contains(action),["document","memory"].contains(source_kind),knowledgeSHA(source_digest),
              (1...2147483646).contains(previous_revision),revision==previous_revision+1,
              knowledgeInstant(previous_expires_at) != nil,knowledgeInstant(created_at) != nil,historical_copies_retained,
              action=="forget" ? payload_erased&&expires_at==nil : !payload_erased&&expires_at.flatMap(knowledgeInstant) != nil else{throw APIError.invalidResponse}
    }
}
struct KnowledgeLifecycleReport:Decodable {
    let schema:String
    let workspace_id,actor_id:UUID
    let action:String
    let command_id:UUID?
    let source_kind:String?
    let source_id:UUID?
    let source:KnowledgeLifecycleSource?
    let sources:[KnowledgeLifecycleSource]
    let citation:KnowledgeExactCitation?
    let receipt:KnowledgeLifecycleReceipt?
    let history:[KnowledgeLifecycleReceipt]
    let next_cursor:KnowledgeLifecycleCursor?
    let reused:Bool
    let retention_max_days:Int
    let historical_copies_retained:Bool

    static func confirmed(_ data:Data,workspace:UUID,actor:UUID,command:[String:Any])throws->Self {
        let value=try JSONDecoder().decode(Self.self,from:data)
        let mutation=["retention","forget"].contains(value.action)
        let target=(command["source_id"] as? String).flatMap(UUID.init(uuidString:))
        let commandID=(command["command_id"] as? String).flatMap(UUID.init(uuidString:))
        guard value.schema=="thinkframe.knowledge-lifecycle.v1",value.workspace_id==workspace,value.actor_id==actor,
              ["list","read","citation","retention","forget"].contains(value.action),value.action==command["action"] as? String,
              value.command_id==commandID,value.source_kind==command["source_kind"] as? String,value.source_id==target,
              mutation==(value.receipt != nil),!value.reused||mutation,value.retention_max_days==90,value.historical_copies_retained,
              value.sources.count<=50,value.history.count<=50,Set(value.sources.map(\.id)).count==value.sources.count,
              Set(value.history.map(\.command_id)).count==value.history.count else{throw APIError.invalidResponse}
        for source in value.sources {try source.validate(workspace)}
        for source in value.sources+(value.source.map{[$0]} ?? []) {
            guard !(source.visibility=="private"||source.state=="expired")||source.author_id==actor else{throw APIError.invalidResponse}
        }
        for receipt in value.history {try receipt.validate(workspace,actor)}
        if let source=value.source {
            try source.validate(workspace)
            guard source.source_id==target,source.source_kind==value.source_kind else{throw APIError.invalidResponse}
        }
        if value.action=="list" {
            guard value.source==nil,value.citation==nil,value.source_id==nil,value.source_kind==nil else{throw APIError.invalidResponse}
            var previous:KnowledgeLifecycleCursor?
            if let before=command["before"] as? [String:Any] {
                previous=try JSONDecoder().decode(KnowledgeLifecycleCursor.self,from:JSONSerialization.data(withJSONObject:before))
            }
            for source in value.sources {
                if let previous {guard source.cursor.precedes(previous) else{throw APIError.invalidResponse}}
                previous=source.cursor
            }
            if let next=value.next_cursor {guard value.sources.count==50,let last=value.sources.last,next.samePosition(last.cursor) else{throw APIError.invalidResponse}}
        }else {guard value.sources.isEmpty,value.next_cursor==nil else{throw APIError.invalidResponse}}
        if value.action=="read"||value.action=="retention" && !value.reused {guard value.source != nil else{throw APIError.invalidResponse}}
        if value.action=="forget" {guard value.source==nil else{throw APIError.invalidResponse}}
        if value.action=="citation" {
            guard let citation=value.citation,let source=value.source,source.source_kind=="document",source.state=="live",
                  citation.document_id==source.source_id,citation.workspace_id==workspace,citation.author_id==source.author_id,
                  citation.revision==source.source_digest,citation.ordinal==command["ordinal"] as? Int,(0...511).contains(citation.ordinal),
                  citation.ordinal<source.chunk_count,(0...262143).contains(citation.start_character),(1...262144).contains(citation.end_character),
                  (1...1024).contains(citation.content.unicodeScalars.count),citation.end_character-citation.start_character==citation.content.unicodeScalars.count,
                  citation.title==source.label,citation.visibility==source.visibility,
                  knowledgeSameTime(citation.created_at,source.created_at),knowledgeSameTime(citation.expires_at,source.expires_at),
                  SHA256.hash(data:Data(citation.content.utf8)).map({String(format:"%02x",$0)}).joined()==citation.content_digest else{throw APIError.invalidResponse}
        }else {guard value.citation==nil else{throw APIError.invalidResponse}}
        if let receipt=value.receipt {
            try receipt.validate(workspace,actor)
            guard receipt.command_id==commandID,receipt.action==value.action,receipt.source_kind==value.source_kind,receipt.source_id==target,
                  receipt.source_digest==command["source_digest"] as? String,receipt.previous_revision==command["expected_revision"] as? Int,
                  value.action != "retention" || knowledgeSameTime(receipt.expires_at ?? "",command["expires_at"] as? String ?? "") else{throw APIError.invalidResponse}
            if let current=value.source {guard current.source_digest==receipt.source_digest,current.lifecycle_revision>=receipt.revision,
                current.lifecycle_revision != receipt.revision || knowledgeSameTime(current.expires_at,receipt.expires_at ?? "") else{throw APIError.invalidResponse}}
        }
        return value
    }
}

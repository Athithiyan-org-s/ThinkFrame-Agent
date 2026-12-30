import Foundation

struct AuditMoment:Comparable {
    let microseconds:Int64
    static func <(left:Self,right:Self)->Bool {left.microseconds<right.microseconds}
    static func parse(_ value:String)->Self? {
        guard let expression=try? NSRegularExpression(pattern:"^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.([0-9]{1,6}))?(Z|[+-][0-9]{2}:[0-9]{2})$"),
              let match=expression.firstMatch(in:value,range:NSRange(value.startIndex...,in:value)),
              let base=Range(match.range(at:1),in:value),let zone=Range(match.range(at:3),in:value) else{return nil}
        let parser=ISO8601DateFormatter();parser.formatOptions=[.withInternetDateTime]
        guard let instant=parser.date(from:String(value[base])+String(value[zone])) else{return nil}
        let fraction=Range(match.range(at:2),in:value).map{String(value[$0])} ?? ""
        guard let micros=Int64(fraction+String(repeating:"0",count:6-fraction.count)) else{return nil}
        return Self(microseconds:Int64(instant.timeIntervalSince1970.rounded())*1000000+micros)
    }
}
func auditTimestamp(_ value:Date)->String {
    let parser=ISO8601DateFormatter();parser.formatOptions=[.withInternetDateTime,.withFractionalSeconds];return parser.string(from:value)
}
private func auditOptional(_ value:String?)->Any {value.map{$0 as Any} ?? NSNull()}
struct AuditCursor:Codable,Equatable {
    let created_at:String
    let id:UUID
    func precedes(_ other:Self)->Bool {
        guard let left=AuditMoment.parse(created_at),let right=AuditMoment.parse(other.created_at) else{return false}
        return left==right ? id.uuidString.lowercased()<other.id.uuidString.lowercased():left<right
    }
    func samePosition(_ other:Self)->Bool {id==other.id&&AuditMoment.parse(created_at)==AuditMoment.parse(other.created_at)}
}
struct AuditCommand:Codable,Equatable {
    let scope:String
    let organization_id,selected_workspace_id:UUID?
    let from_created_at,to_created_at,category:String?
    let limit:Int
    let before_created_at:String?
    let before_id:UUID?
    var cursor:AuditCursor? {if let before_created_at,let before_id{return AuditCursor(created_at:before_created_at,id:before_id)};return nil}
    func validate(workspace:UUID)throws {
        guard ["workspace","organization"].contains(scope),(1...100).contains(limit),(before_created_at==nil)==(before_id==nil),
              before_created_at.map({AuditMoment.parse($0) != nil}) ?? true,
              category.map({$0.range(of:"^[a-z][a-z0-9]{0,31}$",options:.regularExpression) != nil}) ?? true else{throw APIError.configuration}
        if scope=="workspace" {
            guard organization_id==nil,selected_workspace_id==nil,from_created_at==nil,to_created_at==nil else{throw APIError.configuration}
        }else{
            guard organization_id != nil,selected_workspace_id==nil||selected_workspace_id==workspace,
                  let start=from_created_at.flatMap(AuditMoment.parse),let end=to_created_at.flatMap(AuditMoment.parse),
                  start<end,end.microseconds-start.microseconds<=31*86400*1000000 else{throw APIError.configuration}
            if let time=before_created_at.flatMap(AuditMoment.parse){guard start<=time,time<end else{throw APIError.configuration}}
        }
    }
    var query:[URLQueryItem] {
        var items=[URLQueryItem(name:"limit",value:String(limit))]
        if let from_created_at{items.append(URLQueryItem(name:"from_created_at",value:from_created_at))}
        if let to_created_at{items.append(URLQueryItem(name:"to_created_at",value:to_created_at))}
        if let category{items.append(URLQueryItem(name:"category",value:category))}
        if let selected_workspace_id{items.append(URLQueryItem(name:"workspace_id",value:selected_workspace_id.uuidString.lowercased()))}
        if let before_created_at,let before_id{items.append(URLQueryItem(name:"before_created_at",value:before_created_at));items.append(URLQueryItem(name:"before_id",value:before_id.uuidString.lowercased()))}
        return items
    }
    var payload:[String:Any] {
        ["scope":scope,"organization_id":auditOptional(organization_id?.uuidString.lowercased()),
         "selected_workspace_id":auditOptional(selected_workspace_id?.uuidString.lowercased()),
         "from_created_at":auditOptional(from_created_at),"to_created_at":auditOptional(to_created_at),
         "category":auditOptional(category),"limit":limit,"before_created_at":auditOptional(before_created_at),
         "before_id":auditOptional(before_id?.uuidString.lowercased())]
    }
}
struct AuditEvent:Codable,Equatable,Identifiable {
    let id:UUID
    let actor_user_id:UUID?
    let workspace_id:UUID
    let event_type,created_at:String
    var cursor:AuditCursor {AuditCursor(created_at:created_at,id:id)}
}
struct AuditPage:Codable,Equatable {
    let events:[AuditEvent]
    let next_cursor:AuditCursor?
    static func confirmed(_ data:Data,scope:[UUID],command:AuditCommand)throws->Self {
        let value=try JSONDecoder().decode(Self.self,from:data)
        guard let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],Set(raw.keys)==Set(["events","next_cursor"]),
              let rows=raw["events"] as? [[String:Any]],rows.count==value.events.count,
              rows.allSatisfy({Set($0.keys)==Set(["id","actor_user_id","workspace_id","event_type","created_at"])}),
              value.events.count<=command.limit,Set(value.events.map(\.id)).count==value.events.count else{throw APIError.invalidResponse}
        var previous=command.cursor
        for event in value.events {
            guard scope.contains(event.workspace_id),event.event_type.range(of:"^[a-zA-Z0-9_.:-]{1,128}$",options:.regularExpression) != nil,
                  let time=AuditMoment.parse(event.created_at),previous.map({event.cursor.precedes($0)}) ?? true,
                  command.category.map({event.event_type.hasPrefix($0+".")}) ?? true else{throw APIError.invalidResponse}
            if command.scope=="organization" {
                guard let start=command.from_created_at.flatMap(AuditMoment.parse),let end=command.to_created_at.flatMap(AuditMoment.parse),
                      start<=time,time<end else{throw APIError.invalidResponse}
            }
            previous=event.cursor
        }
        if let next=value.next_cursor {
            guard let rawCursor=raw["next_cursor"] as? [String:Any],Set(rawCursor.keys)==Set(["created_at","id"]),
                  value.events.count==command.limit,let last=value.events.last,next.samePosition(last.cursor) else{throw APIError.invalidResponse}
        }else{guard raw["next_cursor"] is NSNull else{throw APIError.invalidResponse}}
        return value
    }
}
struct NativeAuditPage:Codable {
    let schema:String
    let actor_id,workspace_id:UUID
    let organization_id:UUID?
    let command:AuditCommand
    let scope_workspaces:[UUID]
    let page:AuditPage
    func samePage(_ other:Self)->Bool {scope_workspaces==other.scope_workspaces&&command==other.command&&page==other.page}
    func export()throws->Data {
        let events:[[String:Any]]=page.events.map{event in
            ["id":event.id.uuidString.lowercased(),"actor_user_id":auditOptional(event.actor_user_id?.uuidString.lowercased()),
             "workspace_id":event.workspace_id.uuidString.lowercased(),"event_type":event.event_type,"created_at":event.created_at]
        }
        let cursor:Any=page.next_cursor.map{["created_at":$0.created_at,"id":$0.id.uuidString.lowercased()] as Any} ?? NSNull()
        let value:[String:Any]=["schema":"thinkframe.native-audit-export.v1","actor_id":actor_id.uuidString.lowercased(),
            "workspace_id":workspace_id.uuidString.lowercased(),"organization_id":auditOptional(organization_id?.uuidString.lowercased()),
            "scope_workspaces":scope_workspaces.map{$0.uuidString.lowercased()},"query":command.payload,
            "page":["events":events,"next_cursor":cursor],"exported_at":auditTimestamp(Date()),"history_complete":false,
            "content":"content_free_event_metadata","provenance":"authenticated_activity_read"]
        return try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
    }
}

func auditAuthorizedScope(_ memberships:[Membership],workspace:UUID,command:AuditCommand)throws->[UUID] {
    guard memberships.count<=1000,Set(memberships.map(\.id)).count==memberships.count,
          memberships.allSatisfy({$0.status=="active"&&["owner","admin","manager","member","viewer"].contains($0.role)&&($0.workspaces==nil||$0.workspaces?.id==$0.id)}),
          let anchor=memberships.first(where:{$0.id==workspace}),["owner","admin"].contains(anchor.role) else{throw APIError.denied}
    if command.scope=="workspace" {return [workspace]}
    guard let organization=command.organization_id,anchor.workspaces?.kind=="organization",anchor.workspaces?.organization_id==organization else{throw APIError.denied}
    if command.selected_workspace_id != nil{return [workspace]}
    let allowed=memberships.filter{["owner","admin"].contains($0.role)&&$0.workspaces?.kind=="organization"&&$0.workspaces?.organization_id==organization}
        .map(\.id).sorted{$0.uuidString.lowercased()<$1.uuidString.lowercased()}
    guard (1...100).contains(allowed.count),allowed.contains(workspace) else{throw APIError.denied}
    return allowed
}

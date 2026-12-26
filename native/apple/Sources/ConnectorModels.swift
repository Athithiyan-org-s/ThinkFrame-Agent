import Foundation

let connectorIDs = ["github", "orcid", "crossref", "datacite", "gemini"]

func connectorDate(_ value:String?) -> Bool {
    guard let value else { return true }
    let parser=ISO8601DateFormatter()
    parser.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    if parser.date(from:value) != nil { return true }
    parser.formatOptions=[.withInternetDateTime]
    return parser.date(from:value) != nil
}

struct ConnectorRegistry:Decodable {
    let schema:String
    let workspace_id,actor_id:UUID
    let observed_at:String
    let entries:[ConnectorEntry]
    let history:[ConnectorActivity]
    let history_complete:Bool
    let history_retention:String
    let remote_probe_performed,execution_authorized:Bool

    func validate(workspace:UUID,actor:UUID,selected:String?) throws {
        guard schema=="thinkframe.connectors.v1", workspace_id==workspace, actor_id==actor,
              connectorDate(observed_at), entries.map(\.id)==(selected.map{[$0]} ?? connectorIDs),
              history.count<=50, Set(history.map(\.id)).count==history.count,
              history_retention=="server_audit_and_bounded_caller_journal",
              !remote_probe_performed, !execution_authorized else { throw APIError.invalidResponse }
        for entry in entries { try entry.validate(workspace:workspace) }
        for event in history {
            guard connectorIDs.contains(event.connector_id), selected==nil || event.connector_id==selected,
                  !event.execution_authorized, connectorDate(event.created_at),
                  event.event.range(of:"^[a-z_]{1,80}$",options:.regularExpression) != nil,
                  event.outcome.map({$0.range(of:"^[a-z_]{1,40}$",options:.regularExpression) != nil}) ?? true,
                  event.connection_revision.map({(0...2147483647).contains($0)}) ?? true,
                  event.credential_revision.map({(0...2147483647).contains($0)}) ?? true,
                  ["server_connection_audit","server_profile_observation","server_public_works_observation","models_list_verification","caller_activity_journal"].contains(event.evidence_source),
                  event.agent.map({["answer","analyze","compose","outline","critique"].contains($0)}) ?? true
            else { throw APIError.invalidResponse }
        }
    }
}

struct ConnectorActivity:Decodable,Identifiable {
    let id:UUID
    let connector_id,event,created_at,evidence_source:String
    let connection_revision,credential_revision:Int?
    let outcome:String?
    let lease_id:UUID?
    let agent:String?
    let execution_authorized:Bool
}

struct ConnectorEntry:Decodable,Identifiable {
    struct Connection:Decodable {
        let state:String
        let revision:Int
        let credential_revision:Int?
        let identity_label:String?
        let credential_stored:Bool
        let credential_kind:String
        let granted_scopes:[String]
        let rotation_pending:Bool
        let verification_expires_at,verification_outcome:String?
    }
    struct Health:Decodable {
        let status:String
        let observed_at,last_success_at,last_outcome:String?
        let evidence_source:String
        let freshness_window_seconds:Int
        let observation_within_window:Bool
    }
    struct Synchronization:Decodable {
        let supported,enabled:Bool
        let credential_revision:Int?
        let next_due_at,lease_until:String?
        let failures:Int
    }
    struct Policy:Decodable {
        let strict_free_required,context_transfer_consent_required,execution_authorized,new_exact_authorization_required:Bool
        let models_with_current_route_evidence:[String]
        let credential_verification_authorizes_inference,workspace_feature_allowed:Bool?
    }
    struct Capability:Decodable,Identifiable {
        let id,label,boundary:String
        let operator_enabled,automatic,external_effect:Bool
    }
    struct ManagementAction:Decodable {
        let operation,method,path:String
        let revision_required,credential_revision_required,explicit_consent_required,remote_request,operator_enabled:Bool
    }
    struct Definition:Decodable {
        let name,authorization,credential_refresh,credential_scope:String
        let capabilities:[Capability]
        let management_actions:[ManagementAction]
        let operator_enabled,operator_configuration_verified,runtime_availability_asserted:Bool
    }
    let id:String
    let connection:Connection
    let health:Health
    let synchronization:Synchronization
    let policy:Policy
    let definition:Definition
    let execution_authorized:Bool

    func allows(_ operation:String)->Bool {
        definition.management_actions.contains{$0.operation==operation && $0.operator_enabled}
    }
    func validate(workspace:UUID) throws {
        let names=["github":"GitHub","orcid":"ORCID","crossref":"Crossref","datacite":"DataCite","gemini":"Gemini"]
        let actions:[String:[String]]=["github":["status","start","reauthorize","sync","repositories","enable_sync","disable_sync","disconnect"],
            "orcid":["status","start","works","disconnect"],"gemini":["status","save","verify","disconnect"],"crossref":[],"datacite":[]]
        let path=id=="gemini" ? "/v1/workspaces/"+workspace.uuidString.lowercased()+"/gemini-connection" : "/v1/"+id+"-profile"
        guard connectorIDs.contains(id), definition.name==names[id], !execution_authorized,
              !policy.execution_authorized, policy.new_exact_authorization_required,
              policy.credential_verification_authorizes_inference != true,
              !definition.operator_configuration_verified, !definition.runtime_availability_asserted,
              (0...2147483647).contains(connection.revision),
              connection.credential_revision.map({(0...2147483647).contains($0)}) ?? true,
              connection.identity_label.map({$0.count<=200}) ?? true,
              ["disconnected","connected","reauthorization_required","pending_authorization","pending_verification","credential_verified","verification_expired","public_lookup"].contains(connection.state),
              ["oauth_token","api_key","none"].contains(connection.credential_kind), connection.granted_scopes.count<=1,
              connectorDate(connection.verification_expires_at),
              connection.verification_outcome.map({["verified","credential_rejected","model_unavailable","rate_limited","provider_unavailable"].contains($0)}) ?? true,
              ["unobserved","observed_success","credential_rejected","rate_limited","review_required","unavailable","unverified_report"].contains(health.status),
              connectorDate(health.observed_at), connectorDate(health.last_success_at),
              (1...300).contains(health.freshness_window_seconds),
              ["server_profile_observation","server_public_works_observation","provider_health_ledger","caller_activity_journal","none"].contains(health.evidence_source),
              health.last_outcome.map({["success","verified","credential_rejected","rate_limited","provider_unavailable","invalid_response","unknown_failure","review_credential","review_cost","requested","returned","rejected"].contains($0)}) ?? true,
              (0...3).contains(synchronization.failures), connectorDate(synchronization.next_due_at), connectorDate(synchronization.lease_until),
              synchronization.credential_revision.map({(0...2147483647).contains($0)}) ?? true,
              policy.models_with_current_route_evidence.count<=16,
              policy.models_with_current_route_evidence.allSatisfy({$0.count<=200}),
              (1...320).contains(definition.credential_scope.count), (1...5).contains(definition.capabilities.count),
              definition.management_actions.count<=8,
              Set(definition.capabilities.map(\.id)).count==definition.capabilities.count,
              Set(definition.management_actions.map(\.operation)).count==definition.management_actions.count,
              ["public_profile_oauth","authenticate_only_oauth","anonymous_exact_doi","user_owned_api_key"].contains(definition.authorization),
              ["explicit_same_account_reauthorization","not_applicable_token_discarded","not_applicable_anonymous","explicit_api_key_replacement"].contains(definition.credential_refresh),
              id=="gemini" || !policy.strict_free_required,
              id=="github" || !synchronization.supported,
              !["orcid","crossref","datacite"].contains(id) || !connection.credential_stored,
              id != "github" || connection.granted_scopes.isEmpty,
              id != "orcid" || connection.granted_scopes.isEmpty || connection.granted_scopes==["/authenticate"]
        else { throw APIError.invalidResponse }
        for capability in definition.capabilities {
            guard capability.id.range(of:"^[a-z_]{1,80}$",options:.regularExpression) != nil,
                  (1...100).contains(capability.label.count), (1...320).contains(capability.boundary.count),
                  !capability.external_effect else { throw APIError.invalidResponse }
        }
        for action in definition.management_actions {
            let expectedMethod=id=="gemini" ? ["status":"GET","save":"PUT","verify":"POST","disconnect":"DELETE"][action.operation] : "POST"
            guard actions[id]?.contains(action.operation)==true, action.path==path, action.method==expectedMethod,
                  action.revision_required==(action.operation != "status"),
                  action.credential_revision_required==(action.operation=="reauthorize"),
                  action.explicit_consent_required==(action.operation=="reauthorize") else { throw APIError.invalidResponse }
        }
    }
}

struct ConnectorProfile:Decodable {
    struct Repository:Decodable {
        let name:String
        let language:String?
        let open_items,stars:Int
        let archived:Bool
        let updated_at:String
    }
    struct Work:Decodable { let title,doi:String }
    let workspace_id,actor_id:UUID
    let revision:Int
    let authorize_url:String?
    let login:String?
    let researcher:String?
    let public_repos:Int?
    let synced_at,linked_at:String?
    let auto_sync:Bool?
    let failures:Int?
    let credential_revision:Int?
    let credential_state:String?
    let rotation_pending:Bool?
    let health_observed_at,last_success_at,last_outcome:String?
    let repositories:[Repository]?
    let snapshot:String?
    let works:[Work]?
    let next_cursor:String?

    func validate(workspace:UUID,actor:UUID,connector:String,operation:String) throws {
        guard workspace_id==workspace, actor_id==actor, (0...2147483647).contains(revision), authorize_url==nil,
              connectorDate(synced_at), connectorDate(linked_at), connectorDate(health_observed_at), connectorDate(last_success_at),
              (repositories != nil)==(connector=="github" && operation=="repositories"),
              (works != nil)==(connector=="orcid" && operation=="works") else { throw APIError.invalidResponse }
        if connector=="github" {
            guard auto_sync != nil, rotation_pending != nil, (0...3).contains(failures ?? -1),
                  (0...2147483647).contains(credential_revision ?? -1),
                  ["disconnected","present","rejected"].contains(credential_state ?? ""),
                  login.map({$0.range(of:"^[a-zA-Z0-9-]{1,39}$",options:.regularExpression) != nil}) ?? true,
                  public_repos.map({$0>=0}) ?? true,
                  last_outcome.map({["success","credential_rejected","rate_limited","provider_unavailable","invalid_response","unknown_failure"].contains($0)}) ?? true,
                  (repositories?.count ?? 0)<=5, researcher==nil, next_cursor==nil,
                  snapshot.map({$0.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil}) ?? true,
                  (operation=="repositories")==((snapshot != nil)) else { throw APIError.invalidResponse }
            for repository in repositories ?? [] {
                guard repository.name.range(of:"^[a-zA-Z0-9._-]{1,100}$",options:.regularExpression) != nil,
                      repository.language.map({$0.count<=80}) ?? true, repository.open_items>=0, repository.stars>=0,
                      connectorDate(repository.updated_at) else { throw APIError.invalidResponse }
            }
        } else {
            guard connector=="orcid", login==nil,
                  researcher.map({$0.range(of:"^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$",options:.regularExpression) != nil}) ?? true,
                  (works?.count ?? 0)<=10, next_cursor==nil || operation=="works",
                  next_cursor.map({$0.utf8.count<=2048 && $0.range(of:"^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]{43}$",options:.regularExpression) != nil}) ?? true,
                  (works ?? []).allSatisfy({$0.title.count<=240 && (1...173).contains($0.doi.utf8.count)})
            else { throw APIError.invalidResponse }
        }
    }
}

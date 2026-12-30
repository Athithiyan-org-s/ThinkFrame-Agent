import SwiftUI

private struct ConnectorDecision {
    let actor:UUID
    let entry:ConnectorEntry
    let operation:String
    let profile:ConnectorProfile?
    let secret:String?
    let cursor:String?
    let detail:String
}

struct ConnectorsView:View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    let api:NativeAPI
    let membership:Membership
    @State private var actor:UUID?
    @State private var registry:ConnectorRegistry?
    @State private var filter=""
    @State private var offset=0
    @State private var profile:ConnectorProfile?
    @State private var profileConnector=""
    @State private var key=""
    @State private var pending:ConnectorDecision?
    @State private var confirmed=false
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()
    @State private var task:Task<Void,Never>?

    private func label(_ value:String)->String {value.replacingOccurrences(of:"_",with:" ")}

    var body:some View {
        Form {
            Section("Supported connectors") {
                Text("This registry reads saved workspace state without contacting a provider. Operator configuration, observed health and execution authorization are separate.")
                Picker("Connector",selection:$filter) {
                    Text("All supported connectors").tag("")
                    ForEach(connectorIDs,id:\.self){Text($0=="orcid" ? "ORCID":$0.capitalized).tag($0)}
                }.onChange(of:filter){_,_ in invalidate();offset=0}
                Button("Refresh connector registry"){load(0)}
                if busy {ProgressView()}
                Text(notice).textSelection(.enabled)
                if let registry {
                    Text("Actor "+registry.actor_id.uuidString+" · Workspace "+registry.workspace_id.uuidString).font(.caption)
                    Text("Snapshot observed "+registry.observed_at).font(.caption)
                    Text("Reading or connecting does not grant agent execution, hosted context transfer or synchronization.").font(.caption)
                }
            }
            if let registry {
                ForEach(registry.entries){entry in
                    Section(entry.definition.name) {
                        Text("Connection: "+label(entry.connection.state))
                        Text("Identity: "+(entry.connection.identity_label ?? "Not linked"))
                        Text("Connection revision \(entry.connection.revision) · Credential revision "+(entry.connection.credential_revision.map(String.init) ?? "Not applicable")).font(.caption)
                        Text(entry.definition.credential_scope)
                        Text("Credential lifecycle: "+label(entry.definition.credential_refresh)).font(.caption)
                        Text(entry.definition.operator_enabled ? "Operator enabled; runtime availability has not been probed." : "New provider activity disabled by the operator.").font(.caption)
                        Text("Stored credential: "+(entry.connection.credential_stored ? "Yes":"No")+" · Scopes: "+(entry.connection.granted_scopes.isEmpty ? "No additional scopes":entry.connection.granted_scopes.joined(separator:", "))).font(.caption)
                        if entry.connection.rotation_pending {Text("A credential rotation is pending. Refresh after completing or cancelling the browser flow.")}
                        DisclosureGroup("Observed health and synchronization") {
                            Text("Health: "+label(entry.health.status)+" · Evidence: "+label(entry.health.evidence_source))
                            Text("Last observation: "+(entry.health.observed_at ?? "Unobserved"))
                            Text("Last success: "+(entry.health.last_success_at ?? "Not reported"))
                            Text("Last outcome: "+(entry.health.last_outcome.map(label) ?? "Not reported"))
                            Text(entry.health.observation_within_window ? "Within the server's \(entry.health.freshness_window_seconds)-second observation window." : "No observation within the server's \(entry.health.freshness_window_seconds)-second window.")
                            Text("No live availability is inferred from this snapshot.")
                            if entry.synchronization.supported {
                                Text("Automatic public-profile sync: "+(entry.synchronization.enabled ? "Enabled":"Disabled"))
                                Text("Failures: \(entry.synchronization.failures) · Credential revision: "+(entry.synchronization.credential_revision.map(String.init) ?? "Not bound"))
                                Text("Next due: "+(entry.synchronization.next_due_at ?? "Not scheduled"))
                                Text("Lease until: "+(entry.synchronization.lease_until ?? "No active lease reported"))
                            } else {Text("Automatic synchronization is not supported for this connector.")}
                        }
                        DisclosureGroup("Capabilities and authorization boundaries") {
                            ForEach(entry.definition.capabilities){capability in
                                Text(capability.label+" · "+(capability.operator_enabled ? "Operator enabled":"Operator disabled")).font(.headline)
                                Text(capability.boundary)
                                if capability.automatic {Text("Requires the separately recorded opt-in and current server policy.").font(.caption)}
                            }
                            Text("New exact execution authorization is required. No external action grant is included.")
                            if entry.id=="gemini" {
                                Text("Strict-free eligibility, context-transfer consent, inference consent, token counting, quotas and provider usage remain independent.")
                                Text("Workspace inference feature: "+(entry.policy.workspace_feature_allowed.map{$0 ? "Allowed by additional policy":"Restricted by additional policy"} ?? "Not reported"))
                                Text("Models with current route evidence: "+(entry.policy.models_with_current_route_evidence.isEmpty ? "None reported":entry.policy.models_with_current_route_evidence.joined(separator:", ")))
                                Text("Model-list verification and this evidence do not authorize inference.")
                            }
                        }
                        if ["github","orcid"].contains(entry.id) {
                            Button("Read current "+entry.definition.name+" status"){readProfile(entry)}
                            if entry.allows("start"), !entry.connection.credential_stored,
                               (entry.id=="github" || entry.connection.identity_label==nil) {
                                Button("Review browser connection"){prepare(entry,"connect")}
                            }
                            if entry.id=="github",entry.allows("reauthorize"),entry.connection.credential_stored,
                               entry.connection.credential_revision != nil {
                                Button("Review same-account credential rotation"){prepare(entry,"reauthorize")}
                            }
                            if profileConnector==entry.id,let profile,profile.revision==entry.connection.revision {
                                profileContent(profile,entry)
                            }
                        }
                        if entry.id=="gemini" {
                            if membership.role != "viewer" {
                                if entry.allows("save") {
                                    SecureField("Replacement Gemini API key",text:Binding(get:{key},set:{key=$0;discard()})).autocorrectionDisabled()
                                    Button("Review encrypted key replacement"){prepare(entry,"save")}
                                        .disabled(!(16...4096).contains(key.utf8.count) || !key.utf8.allSatisfy{(33...126).contains($0)})
                                }
                                if entry.connection.credential_stored && entry.allows("verify") {
                                    Button("Review Models API verification"){prepare(entry,"verify")}
                                }
                                if entry.connection.state != "disconnected" && entry.allows("disconnect") {
                                    Button("Review key disconnection",role:.destructive){prepare(entry,"disconnect")}
                                }
                            }
                            NavigationLink("Gemini connection and conversations"){GeminiView(api:api,membership:membership)}
                        }
                        if ["crossref","datacite"].contains(entry.id) {
                            Text("This connector uses anonymous exact DOI lookup. Select it with an explicitly reviewed answer or analyze operation in Research Studio; no account connection is created.")
                            NavigationLink("Open productivity studios"){Studios(api:api,workspace:membership.id)}
                        }
                    }
                }
                Section("Retained connector activity") {
                    Text("Server audit and a bounded caller activity journal. An empty page is not proof of no earlier activity.").font(.caption)
                    if registry.history.isEmpty {Text("No retained activity on this page.")}
                    ForEach(registry.history){event in
                        DisclosureGroup(event.connector_id+" · "+label(event.event)+" · "+event.created_at) {
                            Text("Evidence: "+label(event.evidence_source))
                            Text("Outcome: "+(event.outcome.map(label) ?? "Not reported"))
                            Text("Connection revision "+(event.connection_revision.map(String.init) ?? "Not reported")+" · Credential revision "+(event.credential_revision.map(String.init) ?? "Not reported"))
                            if let lease=event.lease_id {Text("Lease "+lease.uuidString)}
                            if let agent=event.agent {Text("Agent "+agent)}
                            Text("Activity is not an execution grant.")
                        }
                    }
                    if offset>0 {Button("Newer activity"){load(max(0,offset-50))}}
                    if !registry.history_complete && offset<=29950 {Button("Older retained activity"){load(offset+50)}}
                    Text(registry.history_complete ? "End of the retained selection." : "Additional retained activity may be available.").font(.caption)
                }
            }
            if let pending {
                Section("Confirm exact connector operation") {
                    Text(verbatim:pending.detail).textSelection(.enabled)
                    Toggle("I approve the displayed operation for this exact identity and revision",isOn:$confirmed)
                    Button(["connect","reauthorize"].contains(pending.operation) ? "Continue to the approved browser review":"Submit confirmed operation"){
                        submit(pending)
                    }.disabled(!confirmed)
                    Button("Discard review"){discard();key=""}
                }
            }
        }.disabled(busy || scenePhase != .active).navigationTitle("Integrations")
        .onDisappear{invalidate()}.onChange(of:membership.id){_,_ in invalidate()}
        .onChange(of:scenePhase){_,phase in if phase != .active {invalidate()}}
    }

    @ViewBuilder private func profileContent(_ profile:ConnectorProfile,_ entry:ConnectorEntry)->some View {
        Text("Current public identity: "+(profile.login ?? profile.researcher ?? "Not linked"))
        if entry.id=="github",profile.login != nil {
            Text("Public repositories: "+(profile.public_repos.map(String.init) ?? "Not reported"))
            if entry.allows("repositories") {Button("Review public repository request"){prepare(entry,"repositories",profile)}}
            if entry.allows("sync"),profile.credential_state=="present",profile.rotation_pending==false {Button("Review public-profile refresh"){prepare(entry,"sync",profile)}}
            if profile.auto_sync==true {
                Button("Review synchronization withdrawal"){prepare(entry,"disable_sync",profile)}
            } else if entry.allows("enable_sync"),profile.credential_state=="present",profile.rotation_pending==false {
                Button("Review hourly public-profile synchronization"){prepare(entry,"enable_sync",profile)}
            }
        }
        if entry.id=="orcid",profile.researcher != nil,entry.allows("works") {
            Button("Review first public DOI works page"){prepare(entry,"works",profile)}
            if let cursor=profile.next_cursor {Button("Review next public DOI works page"){prepare(entry,"works",profile,cursor:cursor)}}
        }
        if entry.connection.state != "disconnected" && entry.allows("disconnect") {
            Button("Review identity disconnection",role:.destructive){prepare(entry,"disconnect",profile)}
        }
        if let repositories=profile.repositories {
            if repositories.isEmpty {Text("No public repository metadata returned.")}
            ForEach(Array(repositories.enumerated()),id:\.offset){_,repository in
                Text(repository.name+" · "+(repository.language ?? "Language not reported"))
                Text("\(repository.stars) stars · \(repository.open_items) open items · "+(repository.archived ? "Archived":"Active")+" · "+repository.updated_at).font(.caption)
            }
            if let digest=profile.snapshot {Text("Public metadata snapshot "+digest).font(.caption).textSelection(.enabled)}
        }
        if let works=profile.works {
            if works.isEmpty {Text(profile.next_cursor==nil ? "No supported public DOI records returned.":"No supported DOI records on this page; a further page is available.")}
            ForEach(Array(works.enumerated()),id:\.offset){_,work in Text(work.title+"\n"+work.doi).textSelection(.enabled)}
        }
    }

    private func discard(){pending=nil;confirmed=false}
    private func invalidate(){task?.cancel();task=nil;epoch=UUID();actor=nil;registry=nil;profile=nil;key="";busy=false;discard()}

    @MainActor private func refreshed(_ user:UUID,_ start:Int,_ token:UUID) async throws -> ConnectorRegistry {
        guard epoch==token,!Task.isCancelled else{throw APIError.denied}
        var command:[String:Any]=["offset":start]
        if !filter.isEmpty {command["connector_id"]=filter}
        let selected=filter.isEmpty ? nil:filter
        let raw=try await api.templateCommand(membership.id,user,"connectors",command)
        let value=try JSONDecoder().decode(ConnectorRegistry.self,from:raw)
        try value.validate(workspace:membership.id,actor:user,selected:selected)
        guard !Task.isCancelled,epoch==token,try await api.approvalIdentity()==user else {throw APIError.denied}
        return value
    }

    private func load(_ start:Int){
        guard !busy else{return};busy=true;discard();key="";profile=nil;registry=nil;notice=""
        let token=epoch
        task=Task { @MainActor in
            defer{if epoch==token{busy=false;task=nil}}
            do {
                let user=try await api.approvalIdentity()
                guard actor==nil || actor==user else{throw APIError.denied}
                let value=try await refreshed(user,start,token)
                registry=value;actor=user;offset=start;notice="Saved connector state loaded. No provider request was made."
            }catch{if epoch==token{actor=nil;registry=nil;profile=nil;notice="Connector state unavailable. Refresh after checking the current session."}}
        }
    }

    private func readProfile(_ entry:ConnectorEntry){
        guard !busy,let user=actor else{return};busy=true;discard();profile=nil;key=""
        let token=epoch
        task=Task { @MainActor in
            defer{if epoch==token{busy=false;task=nil}}
            do {
                let raw=try await api.templateCommand(membership.id,user,entry.id,["operation":"status"])
                let value=try JSONDecoder().decode(ConnectorProfile.self,from:raw)
                try value.validate(workspace:membership.id,actor:user,connector:entry.id,operation:"status")
                let latest=try await refreshed(user,offset,token)
                registry=latest
                guard latest.entries.first(where:{$0.id==entry.id})?.connection.revision==value.revision else{throw APIError.denied}
                profile=value;profileConnector=entry.id;notice="Current identity status confirmed. Public metadata requests require their own review."
            }catch{if epoch==token{profile=nil;notice="Identity or revision changed. Read the current registry and status again before any operation."}}
        }
    }

    private func prepare(_ entry:ConnectorEntry,_ operation:String,_ profile:ConnectorProfile?=nil,cursor:String?=nil){
        guard !busy,let user=actor,(0..<2147483647).contains(entry.connection.revision),
              registry?.entries.first(where:{$0.id==entry.id})?.connection.revision==entry.connection.revision,
              entry.allows(operation=="connect" ? "start":operation),
              profile.map({$0.actor_id==user && $0.workspace_id==membership.id && $0.revision==entry.connection.revision}) ?? true else{return}
        let details:[String:String]=[
            "connect":"Open the approved browser review to link this public identity. Sign in there as the displayed actor and workspace. No connection is created by opening the page.",
            "reauthorize":"Open the approved browser review for same-account GitHub OAuth rotation. Both connection and credential revisions must still match; only the existing numeric GitHub identity can replace this token. No additional OAuth scopes are requested.",
            "repositories":"Request at most five owned public repository metadata records from GitHub. This does not grant agent access to the returned snapshot.",
            "sync":"Use this stored GitHub credential to request the linked account's public profile once.",
            "enable_sync":"Opt in to bounded hourly public-profile reads using this credential. Signed public push hints may wake these already authorized reads. Synchronization stops after three failures and grants no repository write or agent execution permission.",
            "disable_sync":"Withdraw automatic public-profile synchronization and its active lease. Keep the current identity connection.",
            "works":"Request one page of up to ten public DOI records from ORCID. Any continuation is bound to this researcher identity and is consumed once.",
            "save":"Send the entered replacement key only to the configured authenticated server for encrypted storage. The key stays hidden in this review and is cleared from the input. Existing verification is invalidated; no inference is authorized.",
            "verify":"Contact the Gemini Models API to verify this exact saved credential. Model-list access does not establish free-tier eligibility or inference consent.",
            "disconnect":"Revoke this workspace connection. Provider credentials and pending identity handoffs are revoked by the existing backend contract. Audit and resource accounting remain governed by retention."
        ]
        guard let explanation=details[operation] else{return}
        let secret=operation=="save" ? key:nil
        if let secret {guard (16...4096).contains(secret.utf8.count),secret.utf8.allSatisfy({(33...126).contains($0)}) else{return}}
        key="";confirmed=false
        let detail = [
            explanation,
            "Actor: " + user.uuidString,
            "Workspace: " + membership.id.uuidString,
            "Connector: " + entry.definition.name,
            "Identity: " + (entry.connection.identity_label ?? "Not linked"),
            "Connection revision: \(entry.connection.revision)",
            "Credential revision: " + (entry.connection.credential_revision.map(String.init) ?? "Not applicable"),
            entry.definition.credential_scope
        ].joined(separator: "\n")
        pending = ConnectorDecision(actor: user, entry: entry, operation: operation, profile: profile,
                                    secret: secret, cursor: cursor, detail: detail)
    }

    private func submit(_ decision:ConnectorDecision){
        guard !busy,confirmed,actor==decision.actor else{return}
        busy=true;discard();key="";let token=epoch
        task=Task { @MainActor in
            var acknowledged=false
            defer{if epoch==token{busy=false;task=nil}}
            do {
                guard try await api.approvalIdentity()==decision.actor,epoch==token,!Task.isCancelled else{throw APIError.denied}
                let entry=decision.entry,operation=decision.operation,revision=entry.connection.revision
                if ["connect","reauthorize"].contains(operation) {
                    let url=try await api.connectorLink(workspace:membership.id,actor:decision.actor,connector:entry.id,intent:operation,
                        revision:revision,credentialRevision:operation=="reauthorize" ? entry.connection.credential_revision:nil)
                    guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                    profile=nil;registry=nil
                    notice="Continue the exact review in the approved browser, then return and refresh. No connection or rotation is confirmed yet."
                    openURL(url)
                    return
                }
                if entry.id=="gemini" {
                    let result:GeminiConnection
                    if operation=="save",let secret=decision.secret {result=try await api.saveGeminiConnection(workspace:membership.id,revision:revision,key:secret,actor:decision.actor)}
                    else if operation=="verify" {result=try await api.verifyGeminiConnection(workspace:membership.id,revision:revision,actor:decision.actor)}
                    else if operation=="disconnect" {result=try await api.disconnectGeminiConnection(workspace:membership.id,revision:revision,actor:decision.actor)}
                    else{throw APIError.denied}
                    guard (operation=="verify" && result.revision==revision) || (operation != "verify" && result.revision==revision+1) else{throw APIError.invalidResponse}
                } else {
                    var command:[String:Any]=["operation":operation,"revision":revision]
                    if let cursor=decision.cursor {command["cursor"]=cursor}
                    let raw=try await api.templateCommand(membership.id,decision.actor,entry.id,command)
                    let value=try JSONDecoder().decode(ConnectorProfile.self,from:raw)
                    try value.validate(workspace:membership.id,actor:decision.actor,connector:entry.id,operation:operation)
                    let read=["repositories","works"].contains(operation)
                    guard value.revision==revision+(read ? 0:1),
                          operation != "disconnect" || (entry.id=="github" ? value.credential_state=="disconnected" && value.login==nil:value.researcher==nil),
                          operation != "enable_sync" || value.auto_sync==true,
                          operation != "disable_sync" || value.auto_sync==false,
                          operation=="disconnect" || (entry.id=="github" ? value.login==decision.profile?.login:value.researcher==decision.profile?.researcher)
                    else{throw APIError.invalidResponse}
                    guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                    profile=value;profileConnector=entry.id
                }
                guard try await api.approvalIdentity()==decision.actor,epoch==token,!Task.isCancelled else{throw APIError.denied}
                acknowledged=true
                let latest=try await refreshed(decision.actor,offset,token)
                registry=latest
                if let profile,latest.entries.first(where:{$0.id==profileConnector})?.connection.revision != profile.revision {self.profile=nil}
                notice="Server response confirmed for the reviewed operation. Current connector state and retained activity refreshed; no execution grant was created."
            }catch{if epoch==token{registry=nil;profile=nil;notice=acknowledged ? "Operation response confirmed, but latest state is unavailable. Refresh before another action.":"Operation outcome unconfirmed. Refresh state and activity before a new review. No automatic retry was sent."}}
        }
    }
}

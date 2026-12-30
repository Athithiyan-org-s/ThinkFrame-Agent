import SwiftUI

struct TrainingView:View {
    @Environment(\.scenePhase) private var scenePhase
    let api:NativeAPI
    let membership:Membership
    @State private var actor:UUID?
    @State private var report:TrainingReport?
    @State private var review:TrainingReview?
    @State private var consent=false
    @State private var change:TrainingJob?
    @State private var changeAction="cancel"
    @State private var changeConsent=false
    @State private var recovery:UUID?
    @State private var knownJob=""
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()
    @State private var task:Task<Void,Never>?
    private var canStart:Bool {["owner","admin"].contains(membership.role)}
    private var unreleased:Bool {report?.jobs.contains{$0.release_unconfirmed || $0.state=="reconciliation_required"} ?? false}

    var body:some View {
        Form {
            Section("My training requests") {
                Text("Review a fixed operator-registered model and dataset profile before submitting a training request. Execution requires platform approval. Activation, promotion, rollback and retirement remain separate operator decisions.")
                if !canStart {Text("New training requires an authorized owner or administrator. Current authorized job reads, cancellation and erasure remain available.")}
                if unreleased {Text("A returned job still has unconfirmed process release or requires reconciliation. Read its existing attempt before reviewing another training job.")}
                Button("Read registered profiles and retained jobs"){send("list")}
                TextField("Existing training job UUID",text:$knownJob).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Read this exact job"){if let id=UUID(uuidString:knownJob){send("read",id:id)}}.disabled(UUID(uuidString:knownJob)==nil)
                Text(notice).textSelection(.enabled)
                if let actor {Text("Actor "+actor.uuidString+" · Workspace "+membership.id.uuidString).font(.caption).textSelection(.enabled)}
            }
            if let recovery {
                Section("Unconfirmed job") {
                    Text(recovery.uuidString).textSelection(.enabled)
                    Text("Read this same job before another submission or lifecycle mutation. No mutation is automatically retried.")
                    Button("Read unconfirmed job"){send("read",id:recovery)}
                }
            }
            if let report {
                Section("Registered profiles") {
                    if report.profiles.isEmpty {Text("No currently eligible profile is reported for this actor and workspace. Job management remains available when new training is disabled.")}
                    ForEach(report.profiles){offer in
                        DisclosureGroup(offer.profile.model_id+" · "+offer.profile.mode){TrainingProfileView(profile:offer.profile)}
                        Text("Profile SHA-256 "+offer.profile_sha256+" · Registry SHA-256 "+offer.registry_sha256).font(.caption).textSelection(.enabled)
                        Text("Worker observation "+offer.observed_at+" · Cooperative process slot "+(offer.capacity_available ? "reported available":"unavailable at that observation"))
                        Text("This slot report is not physical CPU/GPU utilization and does not authorize execution.").font(.caption)
                        Button("Review training request"){send("review",id:UUID(),profile:offer.profile_sha256)}
                            .disabled(!canStart || recovery != nil || unreleased || (trainingTime(offer.profile.expires_at) ?? .distantPast)<=Date())
                    }
                }
                Section("My training results") {
                    Text("Up to 30 caller-owned retained jobs are listed. Older known jobs can be read by exact ID.").font(.caption)
                    if report.jobs.isEmpty {Text("No retained jobs returned.")}
                    ForEach(report.jobs){job in
                        DisclosureGroup(job.state.replacingOccurrences(of:"_",with:" ")+" · "+job.id.uuidString){TrainingJobView(job:job)}
                        Button("Read current job"){send("read",id:job.id)}
                        if ["queued","running"].contains(job.state) {
                            Button("Review cancellation"){change=job;changeAction="cancel";changeConsent=false;review=nil}
                                .disabled(job.cancel_requested || recovery != nil)
                        }else if job.erase_requested_at==nil {
                            Button("Review private artifact erasure"){change=job;changeAction="erase";changeConsent=false;review=nil}.disabled(recovery != nil)
                        }
                    }
                }
            }
            if let review {
                Section("Exact training review") {
                    TrainingProfileView(profile:review.profile)
                    Text("Job "+review.job_id.uuidString+" · Actor "+review.actor_id.uuidString+" · Workspace "+review.workspace_id.uuidString).font(.caption).textSelection(.enabled)
                    Text("Decision digest "+review.decision_digest).textSelection(.enabled)
                    DisclosureGroup("Complete immutable review and route"){Text(trainingJSON(review)).font(.caption.monospaced()).textSelection(.enabled)}
                    Toggle("Authorize this exact model, dataset, runtime, device, resource ceilings and retention for this job. Do not activate or promote its output",isOn:$consent)
                    Button("Submit training request"){send("submit",id:review.job_id,profile:review.profile_sha256,exact:review)}
                        .disabled(!consent || !canStart || recovery != nil || unreleased || (trainingTime(review.profile.expires_at) ?? .distantPast)<=Date())
                    Button("Discard training review"){self.review=nil;consent=false}
                }
            }
            if let change {
                Section(changeAction=="cancel" ? "Confirm training cancellation":"Confirm private artifact erasure") {
                    Text("Job "+change.id.uuidString+" · Workspace "+membership.id.uuidString).textSelection(.enabled)
                    Text("Profile "+change.profile_sha256+" · Last observed fence \(change.fence)").font(.caption).textSelection(.enabled)
                    Text(changeAction=="cancel" ? "Request cancellation of this exact job. Process occupancy remains held until release is confirmed." :
                        "Permanently erase this job's retained private outputs and profile content. Audit digests and unresolved resource holds remain. No registered model is activated or retired.")
                    Toggle("Confirm this exact lifecycle request",isOn:$changeConsent)
                    Button(changeAction=="cancel" ? "Confirm cancellation":"Confirm erasure",role:.destructive){send(changeAction,id:change.id)}
                        .disabled(!changeConsent || recovery != nil)
                    Button("Keep current job"){self.change=nil;changeConsent=false}
                }
            }
        }.disabled(busy).navigationTitle("My training requests")
        .overlay{if busy{ProgressView()}}
        .task(id:membership.id){invalidate(clear:true);send("list")}
        .onDisappear{invalidate(clear:false)}
        .onChange(of:scenePhase){_,phase in if phase != .active {invalidate(clear:false)}}
    }
    private func invalidate(clear:Bool){
        task?.cancel();task=nil;epoch=UUID();busy=false;review=nil;consent=false;change=nil;changeConsent=false
        if clear {actor=nil;report=nil;recovery=nil;knownJob="";notice=""}
        else if recovery != nil {notice="Request paused with an unconfirmed job. Read the same job before another mutation."}
    }
    private func send(_ action:String,id:UUID?=nil,profile:String?=nil,exact:TrainingReview?=nil){
        guard !busy,scenePhase == .active else{return}
        if ["review","submit"].contains(action){guard canStart,recovery==nil,!unreleased else{return}}
        if action=="submit" {guard consent,let exact,exact.job_id==id,(trainingTime(exact.profile.expires_at) ?? .distantPast)>Date() else{return}}
        if ["cancel","erase"].contains(action){guard changeConsent,change?.id==id,changeAction==action,recovery==nil else{return}}
        let token=epoch,expectedActor=actor,oldRecovery=recovery
        var command:[String:Any]=["action":action,"consent":["submit","erase"].contains(action)]
        if let id {command["id"]=id.uuidString.lowercased()}
        if let profile {command["profile_sha256"]=profile}
        if let exact {command["decision_digest"]=exact.decision_digest}
        let mutation=["submit","cancel","erase"].contains(action)
        busy=true;consent=false;changeConsent=false;notice="Reading the authoritative training ledger…"
        if action != "submit" {review=nil}
        if mutation {recovery=id;knownJob=id?.uuidString.lowercased() ?? ""}
        task=Task { @MainActor in
            defer{if epoch==token{busy=false;task=nil}}
            do {
                let identity=try await api.approvalIdentity()
                guard epoch==token,!Task.isCancelled,expectedActor==nil || expectedActor==identity else{throw APIError.denied}
                let raw=try await api.templateCommand(membership.id,identity,"training",command)
                guard epoch==token,!Task.isCancelled,try await api.approvalIdentity()==identity else{throw APIError.denied}
                guard epoch==token,!Task.isCancelled else{throw APIError.denied}
                let value=try TrainingReport.confirmed(raw,workspace:membership.id,actor:identity,command:command)
                if action=="submit",let exact {guard value.jobs[0].registry_sha256==exact.registry_sha256 else{throw APIError.invalidResponse}}
                if action=="erase" {guard value.jobs[0].erase_requested_at != nil else{throw APIError.invalidResponse}}
                actor=identity;report=value;review=action=="submit" ? nil:value.review;change=nil
                if mutation || (action=="read" && id==oldRecovery) || (action=="list" && value.jobs.contains{$0.id==oldRecovery}) {recovery=nil}
                switch action {
                case "review":notice="Exact profile and route verified. Review alone does not authorize training."
                case "submit":notice="Training request received. Platform approval is required for execution. Read this job for current progress; its output remains inactive."
                case "cancel":notice="Cancellation request returned the current durable state. Unconfirmed release continues to hold capacity."
                case "erase":notice="Erasure request confirmed. Physical cleanup and unresolved holds remain visible until settled."
                default:notice="Current caller-scoped training profiles and job evidence loaded."
                }
            }catch{if epoch==token{
                review=nil;change=nil;report=nil
                notice=mutation ? "Mutation outcome unconfirmed. Read the same job before another submission. No mutation was retried." :
                    "Training data is unavailable or the session changed. Read the same job or current list before continuing."
            }}
        }
    }
}

private struct TrainingProfileView:View {
    let profile:TrainingProfile
    var body:some View {
        Text("Operator profile "+profile.id.uuidString+" · "+profile.review_reference).textSelection(.enabled)
        Text("Model "+profile.model_id+" · "+profile.model_revision)
        Text("Model manifest "+profile.model_manifest_sha256).font(.caption).textSelection(.enabled)
        Text("Data SHA-256 "+profile.dataset_sha256+" · Data manifest "+profile.dataset_manifest_sha256).font(.caption).textSelection(.enabled)
        Text("Resume manifest "+(profile.resume_manifest_sha256 ?? "No registered resume checkpoint")).font(.caption).textSelection(.enabled)
        Text("\(profile.epochs) epochs · Batch \(profile.batch_size) · Maximum \(profile.max_steps) steps · \(profile.labels) labels · "+profile.mode)
        Text("Last-block setting "+(profile.last_blocks.map(String.init) ?? "not specified")+" · Save optimizer/resume state "+(profile.save_resume_state ? "yes":"no"))
        Text("Runtime: PyTorch "+profile.runtime.torch+" · Transformers "+profile.runtime.transformers+" · safetensors "+profile.runtime.safetensors)
        Text("Device "+profile.device+" · Ceilings: \(profile.max_seconds) seconds, \(profile.memory_mib) MiB memory, \(profile.storage_bytes) storage bytes")
        Text("Retention \(profile.retention_hours) hours · Profile expires "+profile.expires_at)
    }
}
private struct TrainingJobView:View {
    let job:TrainingJob
    var body:some View {
        Group {
        Text("Created "+job.created_at+" · Deadline "+job.deadline+" · Retained until "+job.retained_until).font(.caption)
        Text("Attempt \(job.attempt) · Worker fence \(job.fence) · Dispatch fence "+(job.dispatch_fence.map(String.init) ?? "not dispatched"))
        Text("Cancellation "+(job.cancel_requested ? "requested":"not requested"))
        if let error=job.error_code {Text("Reported error "+error)}
        if let review=job.platform_review {Text("Platform review · "+review.rawValue.replacingOccurrences(of:"_",with:" "))}
        Text(job.release_unconfirmed ? "Process release unconfirmed: occupied capacity and unresolved holds remain." : "No unconfirmed process release reported.")
        Text("Erasure "+(job.erased_at.map{"completed at "+$0} ?? job.erase_requested_at.map{"requested at "+$0+"; physical cleanup pending"} ?? "not requested"))
        Text("Profile SHA-256 "+job.profile_sha256+" · Registry SHA-256 "+job.registry_sha256).font(.caption).textSelection(.enabled)
        Text("Receipt SHA-256 "+(job.receipt_digest ?? "not reported")).font(.caption).textSelection(.enabled)
        }
        if let receipt=job.receipt {
            Text("Authenticated outcome "+receipt.outcome+" · Supervised wall \(receipt.elapsed_ms) ms · Child-process CPU \(receipt.child_cpu_ms) ms")
            Text("Storage "+(receipt.storage_bytes.map{String($0)+" bytes"} ?? "unavailable; unresolved storage remains held conservatively"))
            Text("Training manifest "+(receipt.training_manifest_sha256 ?? "no successful training manifest")).font(.caption).textSelection(.enabled)
            ForEach(receipt.checkpoints){checkpoint in
                Text("Epoch \(checkpoint.epoch) · \(checkpoint.steps) steps · Resume state "+(checkpoint.resumable ? "retained":"not retained"))
                Text(checkpoint.manifest_sha256).font(.caption).textSelection(.enabled)
            }
        }else {Text("No retained authenticated completion receipt is available. A reservation does not establish training success.")}
        Text("No physical GPU utilization is reported. Compute intervals represent reserved device time. Model activation remains disabled.").font(.caption)
        DisclosureGroup("Complete retained profile, receipts and allocation intervals"){Text(trainingJSON(job)).font(.caption.monospaced()).textSelection(.enabled)}
    }
}

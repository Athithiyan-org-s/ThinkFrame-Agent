import SwiftUI
import CryptoKit

struct CaptionRevisions:View {
    let api:NativeAPI
    let workspace,actor,job:UUID
    let generatedDigest,sourceToken,sourceDigest:String
    let streaming:Bool
    let export:(Data,String)->Void
    @State private var history:CaptionHistory?
    @State private var drafts:[String]=[]
    @State private var language=""
    @State private var format="srt"
    @State private var saveConsent=false
    @State private var eraseConsent=false
    @State private var busy=false
    @State private var regenerationBusy=false
    @State private var uncertain=false
    @State private var notice=""
    @State private var prepared:(Data,String)?
    @State private var epoch=UUID()
    @State private var cuePage=0
    private var binding:String {[workspace.uuidString,actor.uuidString,job.uuidString,generatedDigest,sourceToken,sourceDigest,String(streaming)].joined(separator:":")}

    var body:some View {
        DisclosureGroup("Caption text revisions and private export") {
            Text("Text edits preserve their selected generated timing track and remain labelled user-edited. Independently generated tracks require the separate receipt review below; neither operation verifies subtitle alignment.")
            Button("Load current caption head") { Task { await send("read") } }
            Button("Load revision metadata only") { Task { await send("history") } }
            Text(notice)
            if let current=history {
                Text("History version \(current.version) · Current revision \(current.head_revision) · Expires \(current.expires_at)")
                Text("Caption profile v\(current.limits.version): at most \(current.limits.max_cues) cues, \(current.limits.max_bytes) artifact bytes and \(current.limits.duration_ms) ms on the source clock.")
                DisclosureGroup("Source and original receipt") {
                    Text("Source version: "+current.source_token).textSelection(.enabled)
                    Text("Source SHA-256: "+current.source_sha256).textSelection(.enabled)
                    Text("Generated SHA-256: "+current.generated_sha256).textSelection(.enabled)
                    Text("Head SHA-256: "+current.head_sha256).textSelection(.enabled)
                }
                ForEach(current.history) { item in
                    Text("Revision \(item.revision) · "+captionOrigin(item)+" · Timing revision \(item.timing_revision)")
                    Text(item.created_at+" · "+(item.language ?? "Language unspecified")+" · "+item.language_origin.replacingOccurrences(of:"_",with:" "))
                    if !item.available {Text("Track content erased or no longer retained · "+(item.erased_at ?? "Not reported")+". Only provenance metadata remains.")}
                    if let generation=item.generation {
                        DisclosureGroup("Independent generation receipt and source") {
                            Text("Job "+generation.job_id.uuidString+" · Model "+generation.model+" · "+generation.model_revision+" · "+generation.device)
                            Text("Model artifact SHA-256 "+generation.model_digest).textSelection(.enabled)
                            Text("Source "+generation.source_object.uuidString+" · Version "+generation.source_version+" · SHA-256 "+generation.source_sha256).textSelection(.enabled)
                            Text("Generation receipt "+generation.receipt_digest+" · Output SHA-256 "+generation.sha256).textSelection(.enabled)
                            Text("Created "+generation.created_at+" · Expires "+generation.expires_at)
                        }
                    }
                    Button("Read revision \(item.revision)") { Task { await send("read",revision:item.revision) } }.disabled(!item.available)
                }
                if let selected=current.selected,let cues=selected.cues {
                    let editable=selected.available && selected.revision==current.head_revision && selected.sha256==current.head_sha256 && current.version<63 && !uncertain
                    Text("Selected revision \(selected.revision) · "+captionOrigin(selected)+" · Timing revision \(selected.timing_revision)")
                    if !editable { Text("This revision is read-only. Load the current head to prepare an edit when the retained history permits it.") }
                    Text("Cues \(cuePage*32+1)–\(min((cuePage+1)*32,cues.count)) of \(cues.count). Saving includes every cue's text and preserves the entire timing track.")
                    HStack {
                        Button("Previous cues"){cuePage-=1}.disabled(cuePage==0)
                        Button("Next cues"){cuePage+=1}.disabled((cuePage+1)*32>=cues.count)
                    }
                    ForEach(Array(cues.dropFirst(cuePage*32).prefix(32))) { cue in
                        Text("Cue \(cue.ordinal) · \(cue.start_ms)–\(cue.end_ms) ms (fixed)")
                        TextField("Caption text for cue \(cue.ordinal)",text:Binding(
                            get:{drafts.indices.contains(cue.ordinal-1) ? drafts[cue.ordinal-1] : cue.text},
                            set:{value in if drafts.indices.contains(cue.ordinal-1) { drafts[cue.ordinal-1]=value;saveConsent=false }}
                        )).disabled(!editable)
                    }
                    Text("Each cue permits one printable line, up to 384 UTF-8 bytes, without caption markup.")
                    TextField("Language supplied by you (optional, e.g. en or ta-IN)",text:$language)
                        .disabled(!editable).onChange(of:language){_ in saveConsent=false}
                    Picker("Revision format",selection:$format) { Text("SRT").tag("srt");Text("WebVTT").tag("vtt") }
                        .disabled(!editable).onChange(of:format){_ in saveConsent=false}
                    Toggle("Save this exact text and language as a new immutable revision with the displayed timestamps",isOn:$saveConsent).disabled(!editable)
                    Button("Save user-edited revision") { Task { await send("append") } }
                        .disabled(!editable || !saveConsent || !validDrafts || !validLanguage)
                    Button("Prepare private SRT export") { Task { await send("read",revision:selected.revision,exportFormat:"srt") } }
                    Button("Prepare private WebVTT export") { Task { await send("read",revision:selected.revision,exportFormat:"vtt") } }
                }
                if current.head_revision>0 {
                    Text("Erasing added history removes adopted generated tracks and user-edited text, including unavailable tracks. The original and independently executed media jobs have separate deletion controls. Bounded adoption receipt metadata remains.")
                    Toggle("Permanently erase all displayed added tracks and text edits",isOn:$eraseConsent).disabled(uncertain)
                    Button("Erase added caption history",role:.destructive) { Task { await send("erase") } }
                        .disabled(!eraseConsent || uncertain)
                }
                if current.version>=63 { Text("The shared edit and adoption limit has been reached. Remaining added history can still be erased.") }
            }
            if let (bytes,name)=prepared { Button("Export verified "+name) { export(bytes,name) } }
            CaptionRegeneration(api:api,workspace:workspace,actor:actor,job:job,generatedDigest:generatedDigest,sourceToken:sourceToken,sourceDigest:sourceDigest,streaming:streaming,
                enabled:!busy,onBusy:{value in regenerationBusy=value;if value{saveConsent=false;eraseConsent=false;prepared=nil}},adopted:{value in
                    history=value;uncertain=false;drafts=value.selected?.cues?.map(\.text) ?? [];cuePage=0
                    language=value.selected?.origin=="user_edited" ? value.selected?.language ?? "":""
                    format=value.selected?.mime=="text/vtt" ? "vtt":"srt";prepared=nil;saveConsent=false;eraseConsent=false
                    notice="Caption adoption receipt confirmed. Showing the current server head and retained immutable history."
                },uncertain:{uncertain=true;saveConsent=false;eraseConsent=false},export:export)
        }.disabled(busy || regenerationBusy).onDisappear { invalidate() }.onChange(of:binding) { _,_ in invalidate() }
    }

    private var validDrafts:Bool {
        !drafts.isEmpty && drafts.reduce(0,{$0+$1.utf8.count})<=(history?.limits.max_bytes ?? 0) && drafts.allSatisfy { value in
            !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && value.utf8.count<=384 && !value.contains("-->") &&
            value.rangeOfCharacter(from:CharacterSet.controlCharacters.union(CharacterSet(charactersIn:"<>&")))==nil
        }
    }

    private var validLanguage:Bool {
        let value=language.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty || value.range(of:"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$",options:.regularExpression) != nil
    }

    private func invalidate() {
        epoch=UUID();history=nil;drafts=[];language="";prepared=nil;notice="";cuePage=0
        busy=false;regenerationBusy=false;uncertain=false;saveConsent=false;eraseConsent=false
    }

    @MainActor private func send(_ action:String,revision:Int?=nil,exportFormat:String?=nil) async {
        guard !busy,!regenerationBusy,["history","read","append","erase"].contains(action) else { return }
        let mutation=action=="append" || action=="erase"
        let reviewed=history,selected=history?.selected
        let edited=drafts,userLanguage=language.trimmingCharacters(in:.whitespacesAndNewlines),selectedFormat=format
        if action=="append" {
            guard let reviewed,let selected,reviewed.version<63,!uncertain,saveConsent,validDrafts,validLanguage,
                  selected.available,selected.revision==reviewed.head_revision,selected.sha256==reviewed.head_sha256,
                  selected.cues?.count==edited.count else { return }
        }
        if action=="erase" {
            guard let reviewed,reviewed.head_revision>0,reviewed.version<64,!uncertain,eraseConsent else { return }
        }
        let requestEpoch=epoch
        busy=true;prepared=nil;saveConsent=false;eraseConsent=false
        notice="Contacting private caption history…"
        defer { if epoch==requestEpoch { busy=false } }
        do {
            guard try await api.approvalIdentity()==actor,epoch==requestEpoch,!Task.isCancelled else { throw APIError.denied }
            var body:[String:Any]=["operation":"caption_revisions","action":action,"job_id":job.uuidString.lowercased(),"consent":mutation]
            if mutation,let reviewed { body["expected_version"]=reviewed.version;body["expected_sha256"]=reviewed.head_sha256 }
            if action=="append" {
                body["expected_timing_revision"]=selected?.timing_revision
                body["format"]=selectedFormat;body["language"]=userLanguage.isEmpty ? NSNull() as Any : userLanguage as Any
                body["edits"]=edited.enumerated().map{["ordinal":$0.offset+1,"text":$0.element] as [String:Any]}
            }
            if let revision { body["revision"]=revision }
            if let exportFormat { body["format"]=exportFormat }
            let data=try await api.templateCommand(workspace,actor,"workflow",body)
            let result=try JSONDecoder().decode(CaptionHistory.self,from:data)
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            guard try await api.approvalIdentity()==actor else { throw APIError.denied }
            guard epoch==requestEpoch,!Task.isCancelled else { return }
            try validate(result)
            if let reviewed {guard result.limits==reviewed.limits else{throw APIError.invalidResponse}}
            if let revision {
                guard let expected=reviewed?.history.first(where:{$0.revision==revision}),
                      result.selected?.revision==revision,result.selected?.sha256==expected.sha256 else { throw APIError.invalidResponse }
            }
            if action=="append" {
                guard let reviewed,let old=selected?.cues,let updated=result.selected,let cues=updated.cues,
                      result.version==reviewed.version+1,result.head_revision==result.version,
                      updated.revision==result.head_revision,updated.origin=="user_edited",updated.sha256==result.head_sha256,
                      updated.timing_revision==selected?.timing_revision,updated.generation==selected?.generation,
                      updated.language==(userLanguage.isEmpty ? nil : userLanguage),cues.count==old.count,
                      cues.enumerated().allSatisfy({index,cue in cue.ordinal==old[index].ordinal && cue.start_ms==old[index].start_ms &&
                          cue.end_ms==old[index].end_ms && cue.text==edited[index]}) else { throw APIError.invalidResponse }
            } else if action=="erase" {
                guard let reviewed,result.version==reviewed.version+1,result.head_revision==0,
                      result.head_sha256==generatedDigest,result.history.count==1,
                      result.selected==nil || result.selected?.revision==0 else { throw APIError.invalidResponse }
            } else if action=="read",revision==nil,result.selected?.revision != result.head_revision { throw APIError.invalidResponse }
            if action=="history",result.selected != nil || result.export != nil { throw APIError.invalidResponse }
            if let exportFormat {
                guard let artifact=result.export,artifact.format==exportFormat,let selected=result.selected else {throw APIError.invalidResponse}
                let bytes=try artifact.verifiedBytes(job:job,revision:selected.revision,limits:result.limits)
                prepared=(bytes,artifact.filename)
            }
            history=result;uncertain=false;drafts=result.selected?.cues?.map(\.text) ?? [];cuePage=0
            language=result.selected?.origin=="user_edited" ? result.selected?.language ?? "" : ""
            format=result.selected?.mime=="text/vtt" ? "vtt" : "srt"
            notice=action=="append" ? "Immutable user-edited revision saved. History refreshed from the server." :
                action=="erase" ? "All added generated tracks and text edits erased. The original retains its source-access and retention controls." :
                exportFormat != nil ? "Authenticated export digest verified." :
                action=="history" ? "Revision metadata loaded. Reading caption text still requires current source access." : "Authoritative caption history loaded."
        } catch {
            if epoch==requestEpoch {
                if mutation { uncertain=true }
                notice=mutation ? "Caption operation unconfirmed or history changed. Reload current metadata before another change. No retry was sent." :
                    "Caption read unavailable. Load revision metadata to review or erase retained added tracks. No content was changed."
            }
        }
    }

    private func validate(_ value:CaptionHistory) throws {
        try value.validate(workspace:workspace,actor:actor,job:job,generated:generatedDigest,sourceToken:sourceToken,sourceDigest:sourceDigest,streaming:streaming)
    }
}

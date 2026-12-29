import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

struct PrivateMedia:Decodable,Identifiable {
    let workspace_id,actor_id:UUID
    let path,title:String
    var id:String{path}
    static let types=["png":"image/png","jpg":"image/jpeg","jpeg":"image/jpeg","webp":"image/webp",
                      "wav":"audio/wav","mp3":"audio/mpeg","mp4":"video/mp4","webm":"video/webm",
                      "aiff":"audio/aiff","aif":"audio/aiff","bmp":"image/bmp","mov":"video/quicktime",
                      "flac":"audio/flac","ogg":"audio/ogg","m4a":"audio/mp4","mkv":"video/x-matroska",
                      "srt":"application/x-subrip","vtt":"text/vtt"]
    var suffix:String{String(path.split(separator:".").last ?? "")}
    func valid(_ workspace:UUID,_ actor:UUID)->Bool{
        let prefix=workspace.uuidString.lowercased()+"/"+actor.uuidString.lowercased()+"/"
        let name=String(path.dropFirst(prefix.count))
        return workspace_id==workspace && actor_id==actor && path.hasPrefix(prefix) &&
            name.range(of:"^[a-f0-9-]{36}[.](jpg|png|webp|bmp|wav|mp3|aiff|mp4|webm|mov|mkv|flac|ogg|m4a|srt|vtt)$",options:.regularExpression) != nil
    }
}

private struct MediaFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var bytes:Data
    init(_ bytes:Data){self.bytes=bytes}
    init(configuration:ReadConfiguration)throws{
        guard let data=configuration.file.regularFileContents,data.count<=33554432 else{throw APIError.invalidResponse}
        bytes=data
    }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper{FileWrapper(regularFileWithContents:bytes)}
}

struct MediaLibrary:View {
    let api:NativeAPI
    let workspace:UUID
    private struct Speech:Decodable,Identifiable{
        let actor_id,workspace_id,id:UUID
        let path,model,state,expires_at:String
        let text:String?
    }
    private struct Render:Decodable,Identifiable{
        struct Artifact:Decodable{
            let mime,hex,sha256:String
            let bytes:Int
            func decoded()throws->Data{
                guard (44...16502).contains(bytes),hex.utf8.count==bytes*2,
                      hex.range(of:"^[a-f0-9]+$",options:.regularExpression) != nil else{throw APIError.invalidResponse}
                let chars=Array(hex.utf8)
                var data=Data()
                for i in stride(from:0,to:chars.count,by:2){
                    guard let byte=UInt8(String(decoding:chars[i..<i+2],as:UTF8.self),radix:16) else{throw APIError.invalidResponse}
                    data.append(byte)
                }
                guard SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==sha256 else{throw APIError.invalidResponse}
                return data
            }
        }
        let actor_id,workspace_id,id:UUID
        let state,mime,expires_at:String
        let artifact:Artifact?
    }
    private struct Decision:Identifiable{
        let id=UUID()
        let text:String
        let apply:()->Void
    }
    @State private var entries:[PrivateMedia]=[]
    @State private var jobs:[Speech]=[]
    @State private var renders:[Render]=[]
    @State private var design = #"{"kind":"graphic","palette":[[20,25,40],[240,170,60]],"shapes":[{"kind":"oval","x":24,"y":24,"w":80,"h":80,"color":1}]}"#
    @State private var pendingRender:UUID?
    @State private var actor:UUID?
    @State private var busy=false
    @State private var message=""
    @State private var importing=false
    @State private var exporting=false
    @State private var editing:String?
    @State private var output:MediaFile?
    @State private var filename=""
    @State private var decision:Decision?

    var body:some View{
        Form{
            Section("My files"){
                Text("Upload up to 32 MiB. Media remains private in this workspace. Exported files remain outside ThinkFrame.")
                Button("Refresh files"){load()}
                Button("Choose file"){importing=true}
                #if os(iOS) && !targetEnvironment(macCatalyst)
                if let owner=actor {
                    CameraDraft { data in
                        decision=Decision(text:"Upload this resized photo as a new private PNG in this workspace?") {
                            guard owner==actor else {return}
                            load("copy",copy:(data,"thinkframe-camera.png"))
                        }
                    }.id(workspace.uuidString+owner.uuidString)
                }
                #endif
                if busy{ProgressView()}
                if !message.isEmpty{Text(message)}
                ForEach(entries){ item in
                    DisclosureGroup(item.title){
                        Text(item.path).font(.caption)
                        Button("Save to device"){load("download",item)}
                        if ["wav","jpg","png","webp","bmp","mp4","mov"].contains(item.suffix) {
                            Button(editing==item.path ? "Close editor":"Edit on device"){
                                editing=editing==item.path ? nil:item.path
                            }
                            if editing==item.path { MediaDraft(api:api,row:item,export:{ bytes,name in
                                output=MediaFile(bytes);filename=name;exporting=true
                            },upload:{ bytes,name in
                                decision=Decision(text:"Upload "+name+" as a separate private file?"){
                                    load("copy",copy:(bytes,name))
                                }
                            }) }
                        }
                        if ["wav","aiff","mp3","flac","ogg","m4a","mp4","mov","webm","mkv"].contains(item.suffix) {
                            Button("Transcribe locally"){
                                decision=Decision(text:"Process this PCM audio with the local speech worker and retain the transcript for up to 24 hours?"){
                                    load("submit",item)
                                }
                            }
                        }
                        Button("Delete file",role:.destructive){
                            decision=Decision(text:"Delete "+item.title+" from private storage?"){load("delete",item)}
                        }
                    }.buttonStyle(.borderless)
                }
            }
            NeuralMedia(api:api,workspace:workspace,export:{ data,name in
                output=MediaFile(data);filename=name;exporting=true
            },upload:{ bytes,name in
                decision=Decision(text:"Save a separate private file?"){load("copy",copy:(bytes,name))}
            })
            Section("Background renders"){
                Text("Private local procedural BMP graphics and short WAV melodies. Designs and artifacts expire after 24 hours.")
                Button("Graphic preset"){design = #"{"kind":"graphic","palette":[[20,25,40],[240,170,60]],"shapes":[{"kind":"oval","x":24,"y":24,"w":80,"h":80,"color":1}]}"#}
                Button("Melody preset"){design = #"{"kind":"melody","duration_ms":1000,"notes":[{"start_ms":0,"length_ms":450,"frequency_hz":440,"gain":600}]}"#}
                TextEditor(text:$design).frame(minHeight:160)
                Button("Review and submit render"){
                    let reviewed=design
                    decision=Decision(text:"Render this exact design locally and retain it privately for up to 24 hours?"){render("submit",design:reviewed)}
                }.disabled(pendingRender != nil || design.utf8.count>8192)
                Button("Refresh renders"){render("list")}
                if let pendingRender{
                    Text("Unconfirmed submission: "+pendingRender.uuidString)
                    Button("Clear reference",role:.destructive){
                        decision=Decision(text:"Clear the reference without retrying? The original job may still exist."){self.pendingRender=nil}
                    }
                }
                ForEach(renders){job in
                    DisclosureGroup(job.state+" · "+job.mime){
                        Text(job.id.uuidString)
                        Text("Expires "+job.expires_at)
                        if job.state=="succeeded"{Button("Download verified artifact"){render("read",job.id)}}
                        if ["queued","running"].contains(job.state){Button("Request cancellation"){render("cancel",job.id)}}
                        else{Button("Erase design and artifact",role:.destructive){
                            decision=Decision(text:"Erase retained design and artifact? Exported copies are unaffected."){render("erase",job.id)}
                        }}
                    }.buttonStyle(.borderless)
                }
            }
            Section("Speech jobs"){
                Text("Supported private audio and video are decoded offline to mono 16 kHz PCM, with at most 20 seconds of audio and a 4 MiB source limit.")
                Button("Refresh speech jobs"){load("list")}
                ForEach(jobs){ job in
                    DisclosureGroup(job.state+" · "+(entries.first{$0.path==job.path}?.title ?? job.path)){
                        Text("Expires "+job.expires_at)
                        if let text=job.text{
                            Text(verbatim:text).textSelection(.enabled)
                            ShareLink(item:text){Text("Export transcript")}
                        }else if job.state=="succeeded"{Text("Source unavailable. Transcript hidden.")}
                        if ["queued","running"].contains(job.state){
                            Button("Request cancellation"){load("cancel",nil,job.id)}
                        }else{
                            Button("Erase transcript",role:.destructive){
                                decision=Decision(text:"Erase this job and transcript? The source file remains."){load("erase",nil,job.id)}
                            }
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }.navigationTitle("Private media").disabled(busy)
        .task{load()}
        .fileImporter(isPresented:$importing,allowedContentTypes:PrivateMedia.types.keys.compactMap{UTType(filenameExtension:$0)}){ result in
            if case .success(let url)=result{
                decision=Decision(text:"Upload "+url.lastPathComponent+" to your private workspace storage?"){
                    load("upload",nil,nil,url)
                }
            }
        }
        .fileExporter(isPresented:$exporting,document:output,contentType:.data,defaultFilename:filename){ result in
            output=nil
            if case .failure=result {message="Export not confirmed."}
        }
        .alert(item:$decision){ item in
            Alert(title:Text("Confirm media action"),message:Text(item.text),
                  primaryButton:.default(Text("Confirm")){item.apply()},secondaryButton:.cancel())
        }
    }

    private func render(_ action:String,_ job:UUID?=nil,design reviewed:String?=nil){
        guard !busy else{return}
        busy=true;message=""
        Task { @MainActor in
            defer{busy=false}
            do{
                let user=try await api.approvalIdentity()
                guard actor==nil || actor==user else{throw APIError.denied}
                actor=user
                var command:[String:Any]=["operation":"media_render","action":action,"consent":action=="submit"||action=="erase"]
                var target=job
                if action=="submit"{
                    guard pendingRender==nil,let reviewed,reviewed.utf8.count<=8192,
                          let parsed=try JSONSerialization.jsonObject(with:checkedJSON(Data(reviewed.utf8))) as? [String:Any] else{throw APIError.invalidResponse}
                    target=UUID();pendingRender=target;command["design"]=parsed
                }
                if let target{command["id"]=target.uuidString.lowercased()}
                let data=try await api.templateCommand(workspace,user,"workflow",command)
                let list=try JSONDecoder().decode([Render].self,from:data)
                let precise=ISO8601DateFormatter()
                precise.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
                let seconds=ISO8601DateFormatter()
                let now=Date()
                guard action != "erase" || !list.contains(where:{$0.id==target}) else{throw APIError.invalidResponse}
                guard list.count<=20,Set(list.map{$0.id}).count==list.count,list.allSatisfy({row in
                    row.workspace_id==workspace && row.actor_id==user &&
                    ["queued","running","succeeded","failed","cancelled","reconciliation_required"].contains(row.state) &&
                    (precise.date(from:row.expires_at) ?? seconds.date(from:row.expires_at) ?? .distantPast)>now &&
                    ["image/bmp","audio/wav"].contains(row.mime) &&
                    (row.artifact==nil || (action=="read" && row.state=="succeeded" && row.artifact?.mime==row.mime))
                }) else{throw APIError.invalidResponse}
                if action=="submit" || action=="read"{
                    guard list.count==1,list.first?.id==target else{throw APIError.invalidResponse}
                }
                if action=="read"{
                    guard let row=list.first,let artifact=row.artifact else{throw APIError.invalidResponse}
                    output=MediaFile(try artifact.decoded());filename=row.id.uuidString+(row.mime=="image/bmp" ? ".bmp":".wav");exporting=true
                    message="Export this artifact, or upload an exported copy to private media."
                }else if action=="submit"{
                    renders=list+renders.filter{$0.id != target};pendingRender=nil;message="Render submitted. Refresh to see its result."
                }else{
                    renders=list
                    if action=="list",let pendingRender,list.contains(where:{$0.id==pendingRender}){self.pendingRender=nil}
                    message="Render history refreshed."
                }
            }catch{message="Render action unconfirmed. Refresh before retrying."}
        }
    }

    private func load(_ action:String="files",_ item:PrivateMedia?=nil,_ job:UUID?=nil,_ url:URL?=nil,copy:(Data,String)?=nil){
        guard !busy else{return}
        busy=true;message=""
        Task { @MainActor in
            defer{busy=false}
            do{
                let user=try await api.approvalIdentity()
                guard actor==nil || actor==user else{throw APIError.denied}
                actor=user
                let decoder=JSONDecoder()
                if ["submit","list","cancel","erase"].contains(action){
                    var command:[String:Any]=["operation":"speech","action":action,"consent":action=="submit"||action=="erase"]
                    if action != "list" {command["id"]=(job ?? UUID()).uuidString.lowercased()}
                    command["path"]=item?.path
                    let data=try await api.templateCommand(workspace,user,"workflow",command)
                    let list=try decoder.decode([Speech].self,from:data)
                    guard list.count<=20,list.allSatisfy({ row in
                        row.actor_id==user && row.workspace_id==workspace &&
                        row.path.hasPrefix(workspace.uuidString.lowercased()+"/"+user.uuidString.lowercased()+"/") &&
                        ([".wav",".aiff",".mp3",".flac",".ogg",".m4a",".mp4",".mov",".webm",".mkv"].contains(where:{row.path.hasSuffix($0)})) && (row.text==nil || row.state=="succeeded")
                    }) else{throw APIError.invalidResponse}
                    jobs=list;message=String(jobs.count)+" speech jobs.";return
                }
                func save(_ bytes:Data,_ name:String,_ mime:String) async throws {
                    let raw=try await api.templateCommand(workspace,user,"workflow",["operation":"media_reserve","title":String(name.prefix(120)),"mime":mime])
                    let slots=try decoder.decode([PrivateMedia].self,from:raw)
                    guard slots.count==1,let slot=slots.first,PrivateMedia.types[slot.suffix]==mime else{throw APIError.invalidResponse}
                    _=try await api.mediaObject(workspace,user,slot,"upload",bytes)
                }
                if action=="copy",let (data,name)=copy {
                    try await save(data,name,name.hasSuffix(".wav") ? "audio/wav":"image/png")
                }
                if let url,action=="upload"{
                    guard let mime=PrivateMedia.types[url.pathExtension.lowercased()],url.startAccessingSecurityScopedResource()
                        else{throw APIError.denied}
                    defer{url.stopAccessingSecurityScopedResource()}
                    let handle=try FileHandle(forReadingFrom:url)
                    defer{try? handle.close()}
                    guard let bytes=try handle.read(upToCount:33554433),(1...33554432).contains(bytes.count) else{throw APIError.invalidResponse}
                    try await save(bytes,url.lastPathComponent,mime)
                }
                if let item {
                    let bytes=try await api.mediaObject(workspace,user,item,action,nil)
                    if action=="download"{
                        output=MediaFile(bytes);filename="thinkframe."+item.suffix;exporting=true;return
                    }
                    jobs=[]
                }
                let raw=try await api.templateCommand(workspace,user,"workflow",["operation":"media_list"])
                let list=try decoder.decode([PrivateMedia].self,from:raw)
                guard list.count<=20,list.allSatisfy({$0.valid(workspace,user)}) else{throw APIError.invalidResponse}
                entries=list;message=String(list.count)+" private files."
            }catch{jobs=[];entries=[];message="Action unconfirmed. Refresh files and jobs before retrying."}
        }
    }
}

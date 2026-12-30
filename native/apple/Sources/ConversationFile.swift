import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import CommonCrypto
import Security

private struct ConversationFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= Transcript.limit
        else { throw APIError.invalidResponse }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private struct Transcript: Sendable {
    struct Turn: Decodable, Sendable {
        let id, model, prompt: String
        let answer: String?
    }
    let actor, workspace: UUID
    let title: String?
    let turns: [Turn]
    static let limit = 4 * 1024 * 1024
    static let header = Data("ThinkFrame private conversation v1\n".utf8)

    private static func derive(_ secret: String, salt: Data) throws -> SymmetricKey {
        guard secret.trimmingCharacters(in:.whitespacesAndNewlines).utf16.count >= 16,
              secret.utf16.count <= 256 else { throw APIError.denied }
        var bytes = [UInt8](repeating:0,count:32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        let status = secret.withCString { password in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),password,secret.utf8.count,
                    saltBuffer.bindMemory(to:UInt8.self).baseAddress,salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),600000,&bytes,32)
            }
        }
        guard status == kCCSuccess else { throw APIError.denied }
        return SymmetricKey(data:bytes)
    }

    static func read(_ url: URL, secret: String, actor: UUID, workspace: UUID) throws -> Transcript {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true
        else { throw APIError.invalidResponse }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var input = Data()
        while let block = try file.read(upToCount:65536), !block.isEmpty {
            guard input.count + block.count <= limit else { throw APIError.invalidResponse }
            input.append(block)
        }
        return try decode(input,secret:secret,actor:actor,workspace:workspace)
    }

    static func decode(_ input: Data, secret: String, actor: UUID, workspace: UUID) throws -> Transcript {
        guard input.starts(with:header), input.count > header.count + 44 else { throw APIError.invalidResponse }
        let salt = Data(input.dropFirst(header.count).prefix(16))
        let key = try derive(secret,salt:salt)
        let sealed = try AES.GCM.SealedBox(combined:input.dropFirst(header.count+16))
        var clear = try AES.GCM.open(sealed,using:key,authenticating:header)
        defer { clear.resetBytes(in:0..<clear.count) }
        guard let record = try JSONSerialization.jsonObject(with:clear) as? [String:Any],
              Set(record.keys) == ["actor","workspace","title","turns"],
              record["actor"] as? String == actor.uuidString.lowercased(),
              record["workspace"] as? String == workspace.uuidString.lowercased(),
              record["title"] is NSNull || ((record["title"] as? String)?.utf16.count ?? 101) <= 100,
              let rows = record["turns"] as? [[String:Any]], (1...100).contains(rows.count),
              rows.allSatisfy({ Set($0.keys) == ["id","model","prompt","answer"] })
        else { throw APIError.invalidResponse }
        let turns = try JSONDecoder().decode([Turn].self,from:JSONSerialization.data(withJSONObject:rows))
        guard turns.allSatisfy({ UUID(uuidString:$0.id) != nil && $0.prompt.utf16.count <= 4000 &&
            $0.model.utf16.count <= 200 && ($0.answer?.utf16.count ?? 0) <= 12000 })
        else { throw APIError.invalidResponse }
        return Transcript(actor:actor,workspace:workspace,title:record["title"] as? String,turns:turns)
    }

    func encrypted(_ secret: String) throws -> Data {
        let rows: [[String:Any]] = turns.map {
            ["id":$0.id,"model":$0.model,"prompt":$0.prompt,"answer":($0.answer as Any?) ?? NSNull()]
        }
        let record: [String:Any] = ["actor":actor.uuidString.lowercased(),"workspace":workspace.uuidString.lowercased(),
                                     "title":(title as Any?) ?? NSNull(),"turns":rows]
        var clear = try JSONSerialization.data(withJSONObject:record,options:.withoutEscapingSlashes)
        defer { clear.resetBytes(in:0..<clear.count) }
        var salt = [UInt8](repeating:0,count:16)
        guard SecRandomCopyBytes(kSecRandomDefault,16,&salt) == errSecSuccess,
              clear.count + Self.header.count + 44 <= Self.limit else { throw APIError.invalidResponse }
        let key = try Self.derive(secret,salt:Data(salt))
        guard let sealed = try AES.GCM.seal(clear,using:key,authenticating:Self.header).combined
        else { throw APIError.invalidResponse }
        return Self.header + Data(salt) + sealed
    }

    static func load(_ api: NativeAPI, _ workspace: UUID, _ row: IndexEntry) async throws -> Transcript {
        let actor = try await api.approvalIdentity()
        guard row.actor_id == actor, row.workspace_id == workspace, (1...100).contains(row.turn_count),
              (row.title?.utf16.count ?? 0) <= 100 else { throw APIError.denied }
        var turns: [Turn] = []
        for offset in stride(from:0,to:row.turn_count,by:10) {
            try Task.checkCancellation()
            for run in try await api.geminiRuns(workspace:workspace,thread:row.id,offset:offset) {
                guard run.actor_id == actor, run.workspace_id == workspace, !run.active,
                      run.answer_state != "accounting_pending", run.prompt.utf16.count <= 4000,
                      run.model_id.utf16.count <= 200, (run.answer?.utf16.count ?? 0) <= 12000
                else { throw APIError.denied }
                turns.append(Turn(id:run.id.uuidString.lowercased(),model:run.model_id,prompt:run.prompt,answer:run.answer))
            }
        }
        let latest = try await api.searchIndex(workspace:workspace,query:row.id.uuidString.lowercased(),archived:row.archived)
        guard turns.count == row.turn_count, Set(turns.map(\.id)).count == row.turn_count,
              turns.contains(where:{ $0.id == row.id.uuidString.lowercased() }),
              latest.contains(where:{ $0.id == row.id && $0.actor_id == actor && $0.workspace_id == workspace &&
                  $0.revision == row.revision && $0.conversation_stamp == row.conversation_stamp })
        else { throw APIError.denied }
        return Transcript(actor:actor,workspace:workspace,title:row.title,turns:Array(turns.reversed()))
    }
}

struct ConversationFiles: View {
    let api: NativeAPI
    let workspace: UUID
    let rows: [IndexEntry]
    let append: (String) -> Bool
    @State private var secret = ""
    @State private var repeated = ""
    @State private var notice = ""
    @State private var importing = false
    @State private var exporting = false
    @State private var copy: ConversationFile?
    @State private var text: Transcript?
    @State private var excerpt = ""
    @State private var selected: IndexEntry?
    @State private var copies: NativeAPI.CopyReceipt?
    @State private var deleting: NativeAPI.CopyReceipt.Entry?
    @State private var task: Task<Void,Never>?

    private var workspaceCopies: some View {
        Group {
            Button("Refresh private workspace copies") { run {
                copies = nil
                let actor = try await api.approvalIdentity()
                copies = try await api.chatCopies(workspace,actor:actor,action:"list")
            } }
            if let list = copies {
                Text("\(list.copies.count)/20 encrypted copies · 1 MiB each")
                if !list.enabled { Text("New saves disabled.") }
                ForEach(list.copies) { item in
                    Text("\(item.created_at) · \(item.bytes) bytes")
                    Button("Open with passphrase") { run {
                        text = nil; excerpt = ""
                        var receipt = try await api.chatCopies(workspace,actor:list.actor_id,action:"read",id:item.id)
                        guard let bytes = receipt.ciphertext else { throw APIError.invalidResponse }
                        receipt.ciphertext = nil
                        let password = secret, space = workspace
                        let decoded = try await Task.detached {
                            try Transcript.decode(bytes,secret:password,actor:list.actor_id,workspace:space)
                        }.value
                        guard try await api.approvalIdentity() == list.actor_id, !Task.isCancelled
                        else { throw APIError.denied }
                        copies = receipt; text = decoded
                    } }.disabled(secret.trimmingCharacters(in:.whitespacesAndNewlines).utf16.count < 16)
                    Button("Delete workspace copy",role:.destructive) { deleting = item }
                }
            }
        }.confirmationDialog("Permanently delete this workspace copy? Device files remain.",
            isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),
            titleVisibility:.visible,presenting:deleting) { item in
                if let list = copies {
                    Button("Delete " + item.created_at,role:.destructive) { run {
                        copies = try await api.chatCopies(workspace,actor:list.actor_id,action:"delete",id:item.id)
                        notice = "Workspace copy deleted."
                    } }
                }
            }
    }

    @MainActor private func save(_ row:IndexEntry, toWorkspace:Bool) {
        run {
            let data = try await Transcript.load(api,workspace,row)
            let password = secret
            let bytes = try await Task.detached { try data.encrypted(password) }.value
            guard try await api.approvalIdentity() == data.actor, !Task.isCancelled else { throw APIError.denied }
            if toWorkspace {
                guard bytes.count <= 1048576 else { notice = "Over 1 MiB. Use device export."; return }
                copies = try await api.chatCopies(workspace,actor:data.actor,action:"save",id:UUID(),bytes:bytes)
                notice = "Encrypted workspace copy saved."
            } else {
                copy = ConversationFile(bytes); exporting = true
            }
        }
    }

    var body: some View {
        DisclosureGroup("Encrypted conversation files") {
            Text("Use a unique passphrase of 16–256 characters. Keep it separately. ThinkFrame cannot recover it.")
            SecureField("Passphrase",text:$secret)
            workspaceCopies
            Button("Open .tfc on this device") { importing = true }
            SecureField("Repeat for export",text:$repeated)
            Menu("Export a search result") {
                ForEach(rows) { row in
                    Button(row.title ?? row.preview) { selected = row }.disabled(row.turn_count > 100)
                }
            }.disabled(rows.isEmpty || secret.isEmpty || !secret.utf8.elementsEqual(repeated.utf8))
            if let text {
                Text(text.title ?? "Imported conversation")
                Text("Unverified text. Select only what you want to send.")
                ForEach(text.turns.indices,id:\.self) { index in
                    let turn = text.turns[index]
                    DisclosureGroup("\(index+1) · " + turn.model) {
                        Text(turn.prompt)
                        Button("Select prompt") { excerpt = turn.prompt }
                        if let answer = turn.answer {
                            Text(answer)
                            Button("Select answer") { excerpt = answer }
                        }
                    }
                }
                TextEditor(text:$excerpt).frame(minHeight:90)
                Button("Append reference to draft") { run {
                    guard try await api.approvalIdentity() == text.actor, text.workspace == workspace,
                          !Task.isCancelled, append(excerpt) else { throw APIError.denied }
                    excerpt = ""; notice = "Review your draft before sending."
                } }.disabled(excerpt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("Close decrypted text") { self.text = nil; excerpt = "" }
            }
            Text(notice).font(.caption)
        }
        .disabled(task != nil)
        .confirmationDialog("Export \(selected?.turn_count ?? 0) prompts and released answers? This copy survives deletion and expiry.",
            isPresented:Binding(get:{ selected != nil },set:{ if !$0 { selected = nil } }),titleVisibility:.visible,presenting:selected) { row in
            Button("Encrypt and save to device") { save(row,toWorkspace:false) }
            if let copies, copies.actor_id == row.actor_id, copies.enabled, copies.copies.count < 20 {
                Button("Encrypt and save to workspace") { save(row,toWorkspace:true) }
            }
        }
        .fileExporter(isPresented:$exporting,document:copy,contentType:.data,defaultFilename:"thinkframe-conversation.tfc") { result in
            copy = nil
            notice = (try? result.get()) == nil ? "File not saved." : "Encrypted file saved."
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            text = nil; excerpt = ""
            run {
                let url = try result.get()
                let actor = try await api.approvalIdentity()
                let password = secret, space = workspace
                let decoded = try await Task.detached { try Transcript.read(url,secret:password,actor:actor,workspace:space) }.value
                guard try await api.approvalIdentity() == actor, !Task.isCancelled else { throw APIError.denied }
                text = decoded
            }
        }
        .onDisappear { task?.cancel(); secret = ""; repeated = ""; text = nil; excerpt = "" }
    }

    @MainActor private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        notice = "Processing…"
        task = Task {
            defer { secret = ""; repeated = ""; task = nil }
            notice = ""
            do { try await action() }
            catch { notice = "Unavailable. Check passphrase, account, settled history and size. Refresh copies before retrying." }
        }
    }
}

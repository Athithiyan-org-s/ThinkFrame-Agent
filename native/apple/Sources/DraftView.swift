import SwiftUI
import UniformTypeIdentifiers

struct DraftView: View {
    let api: NativeAPI
    let membership: Membership
    let onUse: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var authorized = false
    @State private var busy = false
    @State private var notice = ""
    @State private var chooseFile = false
    @State private var confirmSave = false
    @State private var confirmClear = false
    @State private var pendingImport: String?
    private var valid: Bool { DeviceDraftStore.validText(text) }
    var body: some View {
        Form {
            Section("Private device draft") {
                Text("Unlock with current workspace membership once. Edit offline while this screen is open. One explicitly saved draft is stored in this device's Keychain, with a seven-day access limit. Signing out clears it. Nothing is uploaded.")
                    .font(.footnote)
                if !authorized {
                    Button("Unlock draft") { Task { await unlock() } }.disabled(busy)
                } else {
                    TextEditor(text: $text).frame(minHeight: 180).disabled(busy)
                        .accessibilityLabel("Private draft text")
                    Text("\(text.utf8.count) / 32768 UTF-8 bytes").font(.caption)
                    if !valid { Text("Draft contains unsupported control characters or exceeds the byte limit.") }
                    Button("Choose text, Markdown or CSV file") { chooseFile = true }.disabled(busy)
                    Button("Save encrypted draft") { confirmSave = true }
                        .disabled(busy || !valid || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Clear saved draft", role: .destructive) { confirmClear = true }.disabled(busy)
                    Button("Use as local chat prompt") {
                        onUse(text); dismiss()
                    }.disabled(busy || !valid || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.utf8.count > 4096)
                    Text("Using the draft only copies text into the local chat form. A separate Send action and current server authorization are required. Gemini transfer is not automatic.").font(.caption)
                }
                if busy { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            }
        }.navigationTitle("Local draft")
        .task { await unlock() }
        .fileImporter(isPresented: $chooseFile, allowedContentTypes: [.plainText,.text,.commaSeparatedText], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, urls.count == 1, let url = urls.first else { return }
            Task { await importFile(url) }
        }
        .confirmationDialog("Replace the one saved device draft?", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("Save encrypted draft") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This replaces any previously saved draft on this device, including one from another workspace.") }
        .confirmationDialog("Clear this workspace's saved draft?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear draft", role: .destructive) { Task { await clear() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Replace the editor text with the selected file?",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } })) {
            Button("Replace editor text") { if let value = pendingImport { text = value }; pendingImport = nil }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        }
        .onDisappear { text = ""; pendingImport = nil; authorized = false }
    }
    @MainActor private func unlock() async {
        guard !busy else { return }
        busy = true; authorized = false; text = ""
        defer { busy = false }
        do {
            let saved = try await api.unlockDraft(workspace: membership.id)
            try Task.checkCancellation()
            text = saved ?? ""; authorized = true; notice = "Draft unlocked on this device."
        } catch { if !Task.isCancelled { notice = "Draft access unavailable. Reconnect and verify membership." } }
    }
    @MainActor private func importFile(_ url: URL) async {
        guard authorized, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let value = try await Task.detached(priority: .userInitiated) { try DeviceDraftStore.readSelectedFile(url) }.value
            try Task.checkCancellation()
            if authorized {
                if text.isEmpty { text = value } else { pendingImport = value }
                notice = "File read locally. No upload performed."
            }
        } catch { if !Task.isCancelled { notice = "Cannot read this file. Use supported UTF-8 text within 32 KiB." } }
    }
    @MainActor private func save() async {
        guard authorized, !busy else { return }
        busy = true; defer { busy = false }
        do { try await api.saveDraft(workspace: membership.id,text: text); notice = "Encrypted draft saved." }
        catch { notice = "Draft could not be saved." }
    }
    @MainActor private func clear() async {
        guard authorized, !busy else { return }
        busy = true; defer { busy = false }
        do { try await api.clearDraft(workspace: membership.id); text = ""; notice = "Draft cleared." }
        catch { notice = "Draft removal could not be confirmed." }
    }
}

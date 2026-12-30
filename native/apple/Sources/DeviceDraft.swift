import Foundation
import Security

struct DraftScope: Codable, Equatable {
    let actor: UUID
    let workspace: UUID
    let apiOrigin: String
    let identityOrigin: String
}

private struct StoredDraft: Codable {
    let scope: DraftScope
    let text: String
    let expires: Date
}

// One explicitly saved draft per device, protected separately from login
// tokens. An account/workspace/server mismatch never returns its contents.
enum DeviceDraftStore {
    static let maximumBytes = 32768
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.thinkframe.mobile.local-draft",
        kSecAttrAccount as String: "current"
    ]

    static func validText(_ value: String) -> Bool {
        value.utf8.count <= maximumBytes && !value.unicodeScalars.contains {
            $0.value < 32 && ![UInt32(9),10,13].contains($0.value)
        }
    }
    private static func record() throws -> StoredDraft? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, data.count <= 256 * 1024 else {
            throw APIError.unavailable
        }
        let record = try JSONDecoder().decode(StoredDraft.self, from: data)
        guard validText(record.text) else { throw APIError.invalidResponse }
        if record.expires <= Date() {
            try clearAll()
            return nil
        }
        guard record.expires.timeIntervalSinceNow <= 7 * 86400 + 60 else { throw APIError.invalidResponse }
        return record
    }
    static func load(scope: DraftScope) throws -> String? {
        guard let saved = try record(), saved.scope == scope else { return nil }
        return saved.text
    }
    static func save(scope: DraftScope, text: String) throws {
        guard validText(text), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw APIError.configuration }
        let data = try JSONEncoder().encode(StoredDraft(scope: scope, text: text, expires: Date().addingTimeInterval(7 * 86400)))
        guard data.count <= 256 * 1024 else { throw APIError.configuration }
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw APIError.unavailable }
        } else if status != errSecSuccess { throw APIError.unavailable }
    }
    static func clear(scope: DraftScope) throws {
        if try record()?.scope == scope { try clearAll() }
    }
    static func clearAll() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APIError.unavailable }
    }
    static func readSelectedFile(_ url: URL) throws -> String {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard ["txt","md","markdown","csv"].contains(url.pathExtension.lowercased()) else { throw APIError.configuration }
        let metadata = try url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let size = metadata.fileSize, (1...maximumBytes).contains(size) else { throw APIError.configuration }
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        var bytes = Data()
        while bytes.count <= maximumBytes {
            let part = try stream.read(upToCount: min(8192,maximumBytes + 1 - bytes.count)) ?? Data()
            if part.isEmpty { break }
            bytes.append(part)
        }
        guard (1...maximumBytes).contains(bytes.count), let value = String(data: bytes, encoding: .utf8),
              validText(value) else { throw APIError.configuration }
        return value
    }
}

import Foundation

nonisolated struct ZLibraryStoredCredentials: Codable, Sendable, Equatable {
    var email: String = ""
    var password: String = ""
    var session: ZLibrarySession?
}

/// Persists Z-Library credentials and session cookies as a `0600` JSON file under
/// `~/Library/Application Support/me.limboy.gull/zlibrary-session.json`.
nonisolated enum ZLibraryCredentialsStore {
    static let filename = "zlibrary-session.json"

    static var defaultURL: URL {
        Storage.directory.appendingPathComponent(filename)
    }

    static func load(from url: URL = defaultURL) -> ZLibraryStoredCredentials? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ZLibraryStoredCredentials.self, from: data)
    }

    @discardableResult
    static func save(_ credentials: ZLibraryStoredCredentials, to url: URL = defaultURL) -> Bool {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(credentials)

            // Create temp file with 0600 upfront so plaintext credentials are never world-readable.
            let tempURL = dir.appendingPathComponent(".\(filename).\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(
                atPath: tempURL.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            ) else {
                return false
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }

            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: url)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            NSLog("Gull: failed to save \(filename): \(error)")
            return false
        }
    }

    @discardableResult
    static func clear(at url: URL = defaultURL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }
}

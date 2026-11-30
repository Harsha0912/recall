import Foundation
import Security

/// The secret every request to the local server must carry, kept in
/// `<data folder>/server-token` (0600, readable by you only).
///
/// A file instead of the Keychain lets curl, scripts and MCP clients read
/// it without a Keychain prompt. Anyone who can read files as you could
/// also read your Keychain items through you, so the file adds no new risk.
/// DECISIONS.md has the full reasoning.
public struct ServerToken: Sendable {
    public static let fileName = "server-token"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public var fileURL: URL {
        dataDirectory.appendingPathComponent(Self.fileName)
    }

    /// The saved token, or nil when there is none yet.
    public func read() throws -> String? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// The saved token, making and saving a new one the first time.
    ///
    /// The app and `recall server run` can both get here first. Creating is
    /// add-only, so one token wins and everyone returns the one on disk.
    public func loadOrCreate() throws -> String {
        if let token = try read() {
            return token
        }
        try save(try Self.randomToken(), replacing: false)
        guard let saved = try read() else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: fileURL.path])
        }
        return saved
    }

    /// Replaces the token with a new random one and returns it. Clients that
    /// used the old token get 401 until they read the new one.
    @discardableResult
    public func rotate() throws -> String {
        let token = try Self.randomToken()
        try save(token, replacing: true)
        return token
    }

    /// 32 random bytes (256 bits) from the system's secure random source,
    /// written as 64 hex characters so it is safe in a header.
    static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Writes a hidden file that is 0600 from the moment it exists, then
    /// moves it into place, so the token is never readable by others, not
    /// even for an instant, and never half written. Each call uses its own
    /// hidden file, so two writers at once cannot take each other's.
    ///
    /// `replacing` renames over any existing token. Without it the file is
    /// linked into place, which fails when a token is already there, and
    /// that token is kept.
    private func save(_ token: String, replacing: Bool) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let partial = dataDirectory.appendingPathComponent(
            ".\(Self.fileName).\(UUID().uuidString).partial"
        )
        let created = fileManager.createFile(
            atPath: partial.path,
            contents: Data((token + "\n").utf8),
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: partial.path])
        }
        defer { unlink(partial.path) }
        let moved =
            replacing
            ? rename(partial.path, fileURL.path) == 0
            : link(partial.path, fileURL.path) == 0 || errno == EEXIST
        guard moved else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

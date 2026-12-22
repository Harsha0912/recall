import Foundation
import RecallStorage
import Security

public struct ServerToken: Sendable {
    public static let fileName = "server-token"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public var fileURL: URL {
        dataDirectory.appendingPathComponent(Self.fileName)
    }

    public func read() throws -> String? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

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

    @discardableResult
    public func rotate() throws -> String {
        let token = try Self.randomToken()
        try save(token, replacing: true)
        return token
    }

    static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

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
        if replacing { return try NewFile.replace(fileURL, with: partial, in: dataDirectory) }
        do {
            try NewFile.place(partial, at: fileURL, in: dataDirectory)
        } catch let error as POSIXError where error.code == .EEXIST {
            return
        }
    }
}

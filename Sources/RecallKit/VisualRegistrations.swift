import Darwin
import Foundation

public enum VisualClientKind: String, CaseIterable, Codable, Sendable {
    case claudeCode = "claude-code"
    case t3
    case codex

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .t3: "T3 Code"
        case .codex: "Codex"
        }
    }
}

package struct VisualImageGrant: Codable, Equatable, Sendable {
    package let id: UUID
    package let team: String
    package let identifier: String

    package init(team: String, identifier: String) {
        self.id = UUID()
        self.team = team
        self.identifier = identifier
    }
}

public struct VisualRegistration: Codable, Equatable, Sendable {
    public let kind: VisualClientKind
    public let id: UUID
    public let created: Date
    package var fullAccess: VisualImageGrant? = nil
}

public struct VisualRegistrations: Sendable {
    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public func registration(for kind: VisualClientKind) throws -> VisualRegistration? {
        try guarded {
            guard let bytes = try file(kind).read() else { return nil }
            let saved = try JSONDecoder().decode(VisualRegistration.self, from: bytes)
            guard saved.kind == kind else { throw AISetupError.unsafe }
            return saved
        }
    }

    public func register(_ kind: VisualClientKind, now: Date) throws -> VisualRegistration {
        try withMutationLock(creatingDirectory: true) {
            if let saved = try registration(for: kind) { return saved }
            let made = VisualRegistration(kind: kind, id: UUID(), created: now)
            do {
                try file(kind).replace(nil, with: Self.encode(made))
            } catch AISetupError.changed {
                guard let saved = try registration(for: kind) else { throw AISetupError.changed }
                return saved
            }
            return made
        }
    }

    package func setFullAccess(_ grant: VisualImageGrant?, for expected: VisualRegistration) throws
    {
        try withMutationLock {
            let profile = file(expected.kind)
            guard let bytes = try profile.read(),
                var current = try? JSONDecoder().decode(VisualRegistration.self, from: bytes),
                current == expected
            else { throw AISetupError.changed }
            current.fullAccess = grant
            try profile.replace(bytes, with: Self.encode(current))
        }
    }

    @discardableResult
    public func revoke(_ kind: VisualClientKind) throws -> VisualRegistration? {
        try withMutationLock(ifMissing: { nil }) {
            let owner = file(kind)
            guard let bytes = try owner.read() else { return nil }
            try owner.replace(bytes, with: nil)
            let receipt = receiptFile(kind)
            try? receipt.replace(receipt.read(), with: nil)
            return try? JSONDecoder().decode(VisualRegistration.self, from: bytes)
        }
    }

    public func owner(of id: UUID) -> VisualClientKind? {
        let owners = VisualClientKind.allCases.filter { (try? registration(for: $0))?.id == id }
        return owners.count == 1 ? owners.first : nil
    }

    @discardableResult
    public func recordConnection(registration id: UUID, at date: Date) -> VisualClientKind? {
        try? withMutationLock { () throws -> VisualClientKind? in
            guard let kind = owner(of: id) else { return nil }
            let receipt = receiptFile(kind)
            let data = try Self.encode(VisualReceipt(id: id, date: date))
            try receipt.replace(receipt.read(), with: data)
            return kind
        }
    }

    public func lastConnection(for kind: VisualClientKind) -> Date? {
        guard let current = try? registration(for: kind),
            let bytes = try? receiptFile(kind).read(),
            let receipt = try? JSONDecoder().decode(VisualReceipt.self, from: bytes),
            receipt.id == current.id
        else { return nil }
        return receipt.date
    }

    private func file(_ kind: VisualClientKind) -> ProfileFile {
        ProfileFile(url: dataDirectory.appendingPathComponent("visual-\(kind.rawValue).json"))
    }

    private func receiptFile(_ kind: VisualClientKind) -> ProfileFile {
        ProfileFile(
            url: dataDirectory.appendingPathComponent("visual-\(kind.rawValue)-connected.json")
        )
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private func withMutationLock<T>(
        creatingDirectory: Bool = false,
        ifMissing: () throws -> T = { throw AISetupError.changed },
        _ work: () throws -> T
    ) throws -> T {
        try guarded {
            let folder = ProfileFile(url: dataDirectory).url
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
            var fd = open(folder.path, flags)
            if fd < 0, errno == ENOENT {
                guard creatingDirectory else { return try ifMissing() }
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                fd = open(folder.path, flags)
            }
            guard fd >= 0 else { throw AISetupError.unsafe }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                throw errno == EWOULDBLOCK ? AISetupError.changed : AISetupError.unsafe
            }
            defer { flock(fd, LOCK_UN) }
            return try work()
        }
    }

    private func guarded<T>(_ work: () throws -> T) throws -> T {
        do {
            return try work()
        } catch let error as AISetupError {
            throw error
        } catch {
            throw AISetupError.unsafe
        }
    }
}

private struct VisualReceipt: Codable {
    let id: UUID
    let date: Date
}

public struct VisualLaunch: Equatable, Sendable {
    public static let serverName = "recall-visual"
    public static let subcommand = ["mcp-visual"]
    public static let codexTextAccess =
        "Codex can also use Recall’s text tools. Screen text and transcripts can reach "
        + "the model provider without a review."

    public let command: String
    public let arguments: [String]

    public init(recall: URL, dataDirectory: URL, registration: VisualRegistration) {
        command = recall.path
        arguments =
            Self.subcommand + [
                "--data-dir", dataDirectory.standardizedFileURL.path,
                "--registration", registration.id.uuidString,
            ]
    }

    public var t3Entry: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let entry = T3Entry(command: command, args: arguments, env: [:])
        return (try? encoder.encode(entry)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public static func codexConnectCommand(recall: URL, dataDirectory: URL) -> String {
        [
            ClaudeSetup.quoted(recall.path), "connect", "--client", "codex", "--visual",
            "--data-dir", ClaudeSetup.quoted(dataDirectory.standardizedFileURL.path),
        ].joined(separator: " ")
    }
}

private struct T3Entry: Encodable {
    let command: String
    let args: [String]
    let env: [String: String]
}

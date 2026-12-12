import Foundation

public struct ClaudeStatus: Codable, Equatable, Sendable {
    public var client: String
    public var connectedAt: Date
    public var lastCallAt: Date?

    public init(client: String, connectedAt: Date, lastCallAt: Date? = nil) {
        self.client = client
        self.connectedAt = connectedAt
        self.lastCallAt = lastCallAt
    }

    public static let unknownClient = "an unnamed assistant"
    static let maxClientLength = 80

    public static func clientName(_ raw: String?) -> String {
        let scalars = (raw ?? "").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let name = String(String.UnicodeScalarView(scalars.prefix(maxClientLength)))
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? unknownClient : name
    }
}

public enum ClaudeStatusFile {
    public static let fileName = "claude-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    public static func write(_ status: ClaudeStatus, in dataDirectory: URL) throws {
        try AppStatusFile.writeJSON(status, to: url(in: dataDirectory))
    }

    public static func read(in dataDirectory: URL) throws -> ClaudeStatus? {
        try AppStatusFile.readJSON(ClaudeStatus.self, from: url(in: dataDirectory))
    }
}

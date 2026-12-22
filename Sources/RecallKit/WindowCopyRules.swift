import CryptoKit
import Foundation
import RecallCore
import RecallStorage

public struct WindowCopyRules: Codable, Equatable, Sendable {
    static let fileName = "own-windows.json"

    var rules: String
    var row: Int64

    static func fingerprint(_ config: RecallConfig) throws -> String {
        let exclusions = config.exclusions
        let hidden = config.claudeHidden
        let parts: [[String]] = [
            exclusions.bundleIDs.sorted(),
            exclusions.hosts.sorted(),
            exclusions.privateWindowMarkers.sorted(),
            ["\(exclusions.recordsPrivateWindows)"],
            hidden.bundleIDs.sorted(),
            hidden.hosts.sorted(),
            hidden.intervals.map {
                "\($0.bundleID) \($0.start.timeIntervalSince1970) \($0.end.timeIntervalSince1970)"
            }.sorted(),
        ]
        return SHA256.hash(data: try JSONEncoder().encode(parts))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func url(in directory: URL) -> URL {
        directory.appendingPathComponent(fileName)
    }

    static func read(in directory: URL) -> WindowCopyRules? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        return try? JSONDecoder().decode(WindowCopyRules.self, from: data)
    }

    package static func shownAfter(_ config: RecallConfig, in directory: URL) -> Int64? {
        guard let saved = read(in: directory), saved.row >= 0,
            let current = try? fingerprint(config), saved.rules == current
        else { return nil }
        return saved.row
    }

    static func settle(_ config: RecallConfig, in directory: URL, database: RecallDatabase) throws {
        let newest = try database.moments.newestRowID()
        let current = try fingerprint(config)
        if let saved = read(in: directory), saved.rules == current,
            (0...newest).contains(saved.row)
        {
            return
        }
        let file = url(in: directory)
        try JSONEncoder().encode(WindowCopyRules(rules: current, row: newest))
            .write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

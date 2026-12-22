import Foundation

public struct ClaudeEntry: Equatable, Sendable {
    let json: Data

    public static func configFile(environment: [String: String]) -> URL {
        let home =
            environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = ClaudeSetup.configDirectory(home: home, environment: environment)
        let older = folder.appendingPathComponent(".config.json")
        if let bytes = try? Data(contentsOf: older), !bytes.isEmpty { return older }
        let moved = environment["CLAUDE_CONFIG_DIR"].map { !$0.isEmpty } ?? false
        return (moved ? folder : home).appendingPathComponent(".claude.json")
    }

    public static func saved(
        _ name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ClaudeEntry? {
        let data: Data
        do {
            data = try Data(contentsOf: configFile(environment: environment))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard !data.isEmpty else { return nil }
        guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let listed = config["mcpServers"] else { return nil }
        guard let servers = listed as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let found = servers[name] else { return nil }
        guard var entry = found as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        if entry["type"] == nil, entry["command"] != nil { entry["type"] = "stdio" }
        return ClaudeEntry(
            json: try JSONSerialization.data(
                withJSONObject: entry,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        )
    }

    private var fields: [String: Any] {
        (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
    }

    var variables: [String: String] {
        guard let env = fields["env"] else { return [:] }
        return env as? [String: String] ?? ["": ""]
    }

    func runs(_ command: String, _ arguments: [String]) -> Bool {
        let fields = fields
        return fields["type"] as? String == "stdio" && fields["command"] as? String == command
            && (fields["args"] ?? [String]()) as? [String] == arguments
    }

    func isOnlyCommand(_ command: String, _ arguments: [String]) -> Bool {
        runs(command, arguments) && variables.isEmpty
            && Set(fields.keys).isSubset(of: ["type", "command", "args", "env"])
    }

    var arguments: [String] { fields["args"] as? [String] ?? [] }

    public var summary: String {
        let fields = fields
        if let command = fields["command"] as? String {
            let arguments = fields["args"] as? [Any] ?? []
            var text = "It runs \(command)"
            if arguments as? [String] == ["mcp"] {
                text += " mcp"
            } else if !arguments.isEmpty {
                text += " with \(arguments.count) argument\(arguments.count == 1 ? "" : "s")"
            }
            var variables = variables
            if let folder = variables.removeValue(forKey: "RECALL_DATA_DIR") {
                text += ", using the data folder \(folder)"
            }
            let names = variables.keys.filter { !$0.isEmpty }.sorted()
            if !names.isEmpty { text += ", and sets \(names.joined(separator: ", "))" }
            return text + "."
        }
        if let host = (fields["url"] as? String).flatMap(URLComponents.init(string:))?.host {
            return "It connects to \(host)."
        }
        return "Recall doesn’t recognize its format."
    }
}

public enum ClaudeConnection: Equatable, Sendable {
    case added
    case alreadyConnected
    case different(ClaudeEntry)
    case unreadable
    case failed(Int32)
    case restored(Int32, copy: URL?)
    case lost(Int32, copy: URL)

    public var isConnected: Bool { self == .added || self == .alreadyConnected }

    public static func restoreCommand(name: String, copy: URL) -> String {
        "claude mcp add-json --scope user \(name) \"$(cat \(ClaudeSetup.quoted(copy.path)))\""
    }
}

public enum ClaudeRemoval: Equatable, Sendable {
    case removed
    case notListed
    case different(ClaudeEntry)
    case unreadable
    case failed
}

struct ClaudeEntryChange {
    let name: String
    let claude: URL
    let environment: [String: String]
    let output: FileHandle?

    func connect(
        adding addition: [String],
        matches: (ClaudeEntry) -> Bool,
        mayReplace: (ClaudeEntry) -> Bool
    ) -> ClaudeConnection {
        let existing: ClaudeEntry?
        do { existing = try saved() } catch { return .unreadable }
        guard let existing else {
            let status = run(addition, output: output)
            return status == 0 ? .added : .failed(status)
        }
        if matches(existing) { return .alreadyConnected }
        guard mayReplace(existing) else { return .different(existing) }
        guard let copy = keepCopy(of: existing) else { return .restored(1, copy: nil) }
        var status = run(["mcp", "remove", "--scope", "user", name], output: .nullDevice)
        if status == 0 { status = run(addition, output: output) }
        return settle(existing, copy: copy, status: status, matches: matches)
    }

    private func settle(
        _ old: ClaudeEntry,
        copy: URL,
        status: Int32,
        matches: (ClaudeEntry) -> Bool
    ) -> ClaudeConnection {
        do {
            if try saved() == nil {
                let json = String(decoding: old.json, as: UTF8.self)
                _ = run(["mcp", "add-json", "--scope", "user", name, json], output: .nullDevice)
            }
            guard let current = try saved() else { return .lost(status, copy: copy) }
            guard current == old || matches(current) else {
                return .restored(status, copy: copy)
            }
            try? FileManager.default.removeItem(at: copy)
            return current == old ? .restored(status, copy: nil) : .added
        } catch {
            return .lost(status, copy: copy)
        }
    }

    private func saved() throws -> ClaudeEntry? {
        try ClaudeEntry.saved(name, environment: environment)
    }

    private func keepCopy(of entry: ClaudeEntry) -> URL? {
        let folder = ClaudeEntry.configFile(environment: environment)
            .resolvingSymlinksInPath().deletingLastPathComponent()
        let copy = folder.appendingPathComponent(
            ".claude-\(name)-before-\(UUID().uuidString.prefix(8)).json"
        )
        do {
            try ProfileFile(url: copy).replace(nil, with: entry.json)
            return copy
        } catch {
            return nil
        }
    }

    func run(_ arguments: [String], output: FileHandle?) -> Int32 {
        let process = Process()
        process.executableURL = claude
        process.arguments = arguments
        process.environment = ClaudeSetup.environment(for: claude, base: environment)
        if let output {
            process.standardOutput = output
            process.standardError = output
        }
        do { try process.run() } catch { return 127 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

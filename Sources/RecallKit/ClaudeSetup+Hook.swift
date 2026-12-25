import Foundation

extension ClaudeSetup {
    public static let hookMatcher = "startup|clear|compact"
    public static let promptHookTimeout = 2

    public static func configDirectory(home: URL, environment: [String: String]) -> URL {
        guard let folder = environment["CLAUDE_CONFIG_DIR"], !folder.isEmpty else {
            return home.appendingPathComponent(".claude")
        }
        return URL(fileURLWithPath: folder, isDirectory: true)
    }

    public static func settingsFile(home: URL, environment: [String: String]) -> URL {
        configDirectory(home: home, environment: environment)
            .appendingPathComponent("settings.json")
    }

    public var hookCommand: String {
        command(forHook: "session-start")
    }

    public var promptHookCommand: String {
        command(forHook: "prompt-submit")
    }

    private func command(forHook name: String) -> String {
        var command = Self.quoted(recall.path) + " hook " + name
        if let folder = customFolder {
            command += " --data-dir " + Self.quoted(folder)
        }
        return command
    }

    public func addingHook(
        to settings: [String: Any],
        promptHook: Bool = false
    ) throws -> [String: Any] {
        var settings = settings
        guard var hooks = settings["hooks"].map({ $0 as? [String: Any] }) ?? [:],
            let groups = hooks["SessionStart"].map({ $0 as? [[String: Any]] }) ?? [],
            let promptGroups = hooks["UserPromptSubmit"].map({ $0 as? [[String: Any]] }) ?? []
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let others = groups.compactMap(Self.withoutRecall)
        let ours: [String: Any] = [
            "matcher": Self.hookMatcher,
            "hooks": [["type": "command", "command": hookCommand]],
        ]
        hooks["SessionStart"] = others + [ours]
        var prompt = promptGroups.compactMap(Self.withoutRecall)
        if promptHook {
            let entry: [String: Any] = [
                "type": "command",
                "command": promptHookCommand,
                "timeout": Self.promptHookTimeout,
            ]
            prompt.append(["hooks": [entry]])
        }
        hooks["UserPromptSubmit"] = prompt.isEmpty ? nil : prompt
        settings["hooks"] = hooks
        return settings
    }

    public func installHook(in link: URL, promptHook: Bool = false) throws {
        let file = link.resolvingSymlinksInPath()
        let saved = try Self.savedSettings(in: file)
        var settings: [String: Any] = [:]
        if !saved.isEmpty {
            let parsed = try JSONSerialization.jsonObject(with: saved)
            guard let object = parsed as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
            }
            settings = object
        }
        let data = try JSONSerialization.data(
            withJSONObject: try addingHook(to: settings, promptHook: promptHook),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.replace(saved, with: data, in: file)
    }

    static func savedSettings(in file: URL) throws -> Data {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let files = FileManager.default
            guard (try? files.destinationOfSymbolicLink(atPath: file.path)) == nil else {
                throw error
            }
            return Data()
        }
    }

    static func replace(_ saved: Data, with data: Data, in file: URL) throws {
        guard try savedSettings(in: file) == saved else {
            throw SettingsChanged()
        }
        try data.write(to: file, options: .atomic)
    }

    struct SettingsChanged: Error, CustomStringConvertible {
        let description = "The file changed in the meantime. Run the command again."
    }

    public static func removePromptHook(in link: URL) throws -> Bool {
        let file = link.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let data = try Data(contentsOf: file)
        guard !data.isEmpty else { return false }
        guard var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard var hooks = settings["hooks"] as? [String: Any],
            let groups = hooks["UserPromptSubmit"] as? [[String: Any]]
        else { return false }
        let others = groups.compactMap(withoutRecall)
        func count(_ groups: [[String: Any]]) -> Int {
            groups.reduce(0) { $0 + (($1["hooks"] as? [Any])?.count ?? 0) }
        }
        guard count(others) < count(groups) else { return false }
        hooks["UserPromptSubmit"] = others.isEmpty ? nil : others
        settings["hooks"] = hooks
        let changed = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try replace(data, with: changed, in: file)
        return true
    }

    static func withoutRecall(_ group: [String: Any]) -> [String: Any]? {
        guard let hooks = group["hooks"] as? [[String: Any]] else { return group }
        let others = hooks.filter {
            ($0["command"] as? String)?.range(
                of: #"recall'? hook (session-start|prompt-submit)"#,
                options: .regularExpression
            ) == nil
        }
        guard !others.isEmpty else { return nil }
        var group = group
        group["hooks"] = others
        return group
    }
}

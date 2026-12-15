import Foundation

extension ClaudeSetup {
    public static let hookMatcher = "startup|clear|compact"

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
        var command = Self.quoted(recall.path) + " hook session-start"
        if let folder = customFolder {
            command += " --data-dir " + Self.quoted(folder)
        }
        return command
    }

    public func addingHook(to settings: [String: Any]) throws -> [String: Any] {
        var settings = settings
        guard var hooks = settings["hooks"].map({ $0 as? [String: Any] }) ?? [:],
            let groups = hooks["SessionStart"].map({ $0 as? [[String: Any]] }) ?? []
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let others = groups.compactMap(Self.withoutRecall)
        let ours: [String: Any] = [
            "matcher": Self.hookMatcher,
            "hooks": [["type": "command", "command": hookCommand]],
        ]
        hooks["SessionStart"] = others + [ours]
        settings["hooks"] = hooks
        return settings
    }

    public func installHook(in link: URL) throws {
        let file = link.resolvingSymlinksInPath()
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: file), !data.isEmpty {
            let parsed = try JSONSerialization.jsonObject(with: data)
            guard let object = parsed as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
            }
            settings = object
        }
        let data = try JSONSerialization.data(
            withJSONObject: try addingHook(to: settings),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: file, options: .atomic)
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

import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let recall = URL(fileURLWithPath: "/Users/a/Applications/Recall.app/Contents/MacOS/recall")

private func sessionStart(_ settings: [String: Any]) -> [[String: Any]] {
    (settings["hooks"] as? [String: Any])?["SessionStart"] as? [[String: Any]] ?? []
}

private func commands(_ group: [String: Any]) -> [String] {
    (group["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
}

@Test func hookRunsTheSignedRecallWithTheCustomFolder() {
    let standard = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let other = ClaudeSetup(recall: recall, dataDirectory: URL(fileURLWithPath: "/Volumes/x/R"))

    #expect(standard.hookCommand == "'\(recall.path)' hook session-start")
    #expect(other.hookCommand == "'\(recall.path)' hook session-start --data-dir '/Volumes/x/R'")
}

@Test func addingTheHookKeepsOtherSettingsAndReplacesAnOldRecallHook() throws {
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let lint: [String: Any] = ["type": "command", "command": "lint"]
    let settings: [String: Any] = [
        "model": "opus",
        "hooks": [
            "PreToolUse": [["matcher": "Bash", "hooks": [lint]]],
            "SessionStart": [
                ["hooks": [["type": "command", "command": "/old/recall hook session-start"]]],
                [
                    "matcher": "startup",
                    "hooks": [
                        ["type": "command", "command": "echo hi"],
                        ["type": "command", "command": "other hook session-start"],
                        ["type": "command", "command": "/old/recall hook session-start"],
                    ],
                ],
            ],
        ],
    ]

    let added = try setup.addingHook(to: settings)
    let twice = try setup.addingHook(to: added)

    #expect(added["model"] as? String == "opus")
    #expect((added["hooks"] as? [String: Any])?["PreToolUse"] != nil)
    #expect(
        sessionStart(added).map(commands)
            == [["echo hi", "other hook session-start"], [setup.hookCommand]]
    )
    #expect(sessionStart(added).last?["matcher"] as? String == "startup|clear|compact")
    #expect(sessionStart(twice).map(commands) == sessionStart(added).map(commands))
}

@Test func addingTheHookRefusesHooksOfAnUnexpectedShape() {
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)

    #expect(throws: (any Error).self) { try setup.addingHook(to: ["hooks": "none"]) }
    #expect(throws: (any Error).self) {
        try setup.addingHook(to: ["hooks": ["SessionStart": "none"]])
    }
}

@Test func installingTheHookWritesANewSettingsFileAndRefusesABrokenOne() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let file = ClaudeSetup.settingsFile(home: root, environment: [:])

    try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data().write(to: file)
    try setup.installHook(in: file)
    let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file))

    #expect(sessionStart(written as? [String: Any] ?? [:]).map(commands) == [[setup.hookCommand]])

    try Data("not json".utf8).write(to: file)

    #expect(throws: (any Error).self) { try setup.installHook(in: file) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
}

@Test func settingsFileFollowsClaudeConfigDirLikeTheMCPEntry() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let config = root.appendingPathComponent("claude-config")
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)

    #expect(
        ClaudeSetup.settingsFile(home: home, environment: [:]).path
            == home.appendingPathComponent(".claude/settings.json").path
    )
    #expect(
        ClaudeSetup.settingsFile(home: home, environment: ["CLAUDE_CONFIG_DIR": ""]).path
            == home.appendingPathComponent(".claude/settings.json").path
    )

    let file = ClaudeSetup.settingsFile(
        home: home,
        environment: ["CLAUDE_CONFIG_DIR": config.path]
    )
    try setup.installHook(in: file)
    let written = try JSONSerialization.jsonObject(
        with: Data(contentsOf: config.appendingPathComponent("settings.json"))
    )

    #expect(file.path == config.appendingPathComponent("settings.json").path)
    #expect(sessionStart(written as? [String: Any] ?? [:]).map(commands) == [[setup.hookCommand]])
    #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path))
}

@Test func removingRecallAlsoDropsAPromptSubmitHookButKeepsOthers() {
    let old = "'/old/recall' hook prompt-submit"
    let promptSubmit: [String: Any] = ["hooks": [["type": "command", "command": old]]]
    let mixed: [String: Any] = [
        "matcher": "",
        "hooks": [
            ["type": "command", "command": "/old/recall hook prompt-submit --data-dir '/x'"],
            ["type": "command", "command": "other hook prompt-submit"],
            ["type": "command", "command": "echo hi"],
        ],
    ]

    #expect(ClaudeSetup.withoutRecall(promptSubmit) == nil)
    #expect(
        ClaudeSetup.withoutRecall(mixed).map(commands)
            == ["other hook prompt-submit", "echo hi"]
    )
}

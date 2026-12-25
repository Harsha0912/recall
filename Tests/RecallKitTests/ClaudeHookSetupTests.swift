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

@Test func installingTheHookLeavesASettingsFileItCannotReadAsItIs() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let file = root.appendingPathComponent("settings.json")
    let mine = #"{"model":"opus"}"#
    try Data(mine.utf8).write(to: file)
    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)

    #expect(throws: (any Error).self) { try setup.installHook(in: file) }

    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(try String(contentsOf: file, encoding: .utf8) == mine)
}

@Test func installingTheHookKeepsALinkWhoseSettingsAreAway() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let link = root.appendingPathComponent("settings.json")
    let away = root.appendingPathComponent("away/settings.json").path
    try files.createSymbolicLink(atPath: link.path, withDestinationPath: away)

    #expect(throws: CocoaError.self) { try setup.installHook(in: link) }

    #expect(try files.destinationOfSymbolicLink(atPath: link.path) == away)
}

@Test func settingsSavedInTheMeantimeAreNotReplaced() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("settings.json")
    let newer = Data(#"{"model":"sonnet"}"#.utf8)
    try newer.write(to: file)

    for saved in [Data(), Data(#"{"model":"opus"}"#.utf8)] {
        #expect(throws: ClaudeSetup.SettingsChanged.self) {
            try ClaudeSetup.replace(saved, with: Data("{}".utf8), in: file)
        }
        #expect(try Data(contentsOf: file) == newer)
    }

    try ClaudeSetup.replace(newer, with: Data("{}".utf8), in: file)
    #expect(try Data(contentsOf: file) == Data("{}".utf8))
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

private func promptSubmit(_ settings: [String: Any]) -> [[String: Any]]? {
    (settings["hooks"] as? [String: Any])?["UserPromptSubmit"] as? [[String: Any]]
}

@Test func promptHookRunsTheSignedRecallWithTheCustomFolder() {
    let standard = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let other = ClaudeSetup(recall: recall, dataDirectory: URL(fileURLWithPath: "/Volumes/x/R"))

    #expect(standard.promptHookCommand == "'\(recall.path)' hook prompt-submit")
    #expect(
        other.promptHookCommand == "'\(recall.path)' hook prompt-submit --data-dir '/Volumes/x/R'"
    )
}

@Test func promptHookIsAddedOnlyWhenAskedForAndHasATimeout() throws {
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)

    let plain = try setup.addingHook(to: [:])
    let asked = try setup.addingHook(to: [:], promptHook: true)
    let entry = try #require(promptSubmit(asked)?.first?["hooks"] as? [[String: Any]]).first

    #expect(promptSubmit(plain) == nil)
    #expect(promptSubmit(asked)?.map(commands) == [[setup.promptHookCommand]])
    #expect(promptSubmit(asked)?.first?["matcher"] == nil)
    #expect(entry?["type"] as? String == "command")
    #expect(entry?["timeout"] as? Int == 2)
    #expect(sessionStart(asked).map(commands) == [[setup.hookCommand]])
}

@Test func connectingAgainWithoutThePromptHookRemovesOnlyRecallsEntry() throws {
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let mine: [String: Any] = ["type": "command", "command": "my-prompt-logger"]
    let quoted: [String: Any] = ["type": "command", "command": "'/old/recall' hook prompt-submit"]
    let groups: [[String: Any]] = [
        ["hooks": [["type": "command", "command": "/old/recall hook prompt-submit"]]],
        ["hooks": [mine, quoted]],
    ]
    let settings: [String: Any] = ["hooks": ["UserPromptSubmit": groups]]

    let added = try setup.addingHook(to: settings, promptHook: true)
    let twice = try setup.addingHook(to: added, promptHook: true)
    let removed = try setup.addingHook(to: added)
    let alone = try setup.addingHook(
        to: try setup.addingHook(to: [:], promptHook: true)
    )

    #expect(
        promptSubmit(added)?.map(commands)
            == [["my-prompt-logger"], [setup.promptHookCommand]]
    )
    #expect(promptSubmit(twice)?.map(commands) == promptSubmit(added)?.map(commands))
    #expect(promptSubmit(removed)?.map(commands) == [["my-prompt-logger"]])
    #expect(promptSubmit(alone) == nil)
    #expect(sessionStart(alone).map(commands) == [[setup.hookCommand]])
}

@Test func promptHookRefusesHooksOfAnUnexpectedShape() {
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)

    #expect(throws: (any Error).self) {
        try setup.addingHook(to: ["hooks": ["UserPromptSubmit": "none"]])
    }
}

@Test func installingThePromptHookWritesItToTheSettingsFile() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hook-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let setup = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let file = ClaudeSetup.settingsFile(
        home: root,
        environment: ["CLAUDE_CONFIG_DIR": root.appendingPathComponent("config").path]
    )

    try setup.installHook(in: file, promptHook: true)
    let on = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
    try setup.installHook(in: file)
    let off = try JSONSerialization.jsonObject(with: Data(contentsOf: file))

    #expect(file.path == root.appendingPathComponent("config/settings.json").path)
    #expect(
        promptSubmit(on as? [String: Any] ?? [:])?.map(commands) == [[setup.promptHookCommand]]
    )
    #expect(promptSubmit(off as? [String: Any] ?? [:]) == nil)
    #expect(sessionStart(off as? [String: Any] ?? [:]).map(commands) == [[setup.hookCommand]])
}

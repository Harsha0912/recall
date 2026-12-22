import Foundation
import RecallCore
import Testing

@testable import RecallKit

private struct Lab {
    let root: URL
    let environment: [String: String]
    let recall = URL(fileURLWithPath: "/Apps/Recall Test/recall")

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-claude-entry-\(UUID().uuidString)")
        environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let script = """
            #!/bin/sh
            cd "${0%/*}" || exit 1
            echo "$2" >> calls
            config="$HOME/.claude.json"
            [ -f "fail-$2" ] && exit 3
            case "$2" in
            remove) echo '{"mcpServers":{}}' > "$config" ;;
            add)
                grep -q "\\"$5\\"" "$config" 2>/dev/null && exit 1
                cp added.json "$config" ;;
            add-json) printf '{"mcpServers":{"%s":%s}}' "$5" "$6" > "$config" ;;
            esac
            """
        try write(script, to: "claude")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    }

    var claude: URL { root.appendingPathComponent("claude") }
    var setup: ClaudeSetup {
        ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    }
    var launch: VisualLaunch {
        VisualLaunch(
            recall: recall,
            dataDirectory: root,
            registration: VisualRegistration(kind: .claudeCode, id: UUID(), created: Date())
        )
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
    }

    func server(_ command: String, _ arguments: [String], name: String = "recall") throws -> String
    {
        let entry: [String: Any] = [
            "type": "stdio", "command": command, "args": arguments, "env": [String: String](),
        ]
        let config = ["mcpServers": [name: entry]]
        return String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
    }

    func saved(_ name: String = "recall") throws -> ClaudeEntry? {
        try ClaudeEntry.saved(name, environment: environment)
    }

    var calls: [String] {
        let text = try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
        return (text ?? "").split(separator: "\n").map(String.init)
    }

    var copies: [URL] {
        let files = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )
        return (files ?? []).filter { $0.lastPathComponent.contains("-before-") }
    }
}

private let custom =
    #"{"mcpServers":{"recall":{"type":"http","url":"https://mine.example/mcp?key=sekret","#
    + #""headers":{"Authorization":"Bearer sekret"}}}}"#

@Test func claudeConnectAddsOnceThenLeavesTheSameEntryAlone() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(lab.server(lab.recall.path, ["mcp"]), to: "added.json")

    #expect(lab.setup.connect(using: lab.claude, environment: lab.environment) == .added)
    #expect(lab.setup.connect(using: lab.claude, environment: lab.environment) == .alreadyConnected)
    #expect(lab.calls == ["add"])
}

@Test func claudeConnectReportsADifferentEntryWithoutRunningClaude() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    let entry = try #require(try lab.saved())

    let result = lab.setup.connect(using: lab.claude, environment: lab.environment)

    #expect(result == .different(entry))
    #expect(entry.summary == "It connects to mine.example.")
    #expect(lab.calls.isEmpty)
    #expect(try lab.saved() == entry)
    #expect(lab.copies.isEmpty)
}

@Test func claudeConnectReplacesOnlyWhatWasApproved() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    try lab.write(lab.server(lab.recall.path, ["mcp"]), to: "added.json")
    let reviewed = try #require(try lab.saved())
    try lab.write(lab.server("/other/recall", ["mcp"]), to: ".claude.json")
    let changed = try #require(try lab.saved())

    let refused = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { $0 == reviewed }
    )
    #expect(refused == .different(changed))
    #expect(lab.calls.isEmpty)

    let replaced = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { $0 == changed }
    )
    #expect(replaced == .added)
    #expect(lab.calls == ["remove", "add"])
    #expect(lab.copies.isEmpty)
}

@Test func claudeConnectPutsTheOldEntryBackWhenAddingFails() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    try lab.write("", to: "fail-add")
    let entry = try #require(try lab.saved())

    let result = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )

    #expect(result == .restored(3, copy: nil))
    #expect(lab.calls == ["remove", "add", "add-json"])
    #expect(try lab.saved() == entry)
    #expect(lab.copies.isEmpty)
}

@Test func claudeConnectKeepsAPrivateCopyWhenTheOldEntryCannotGoBack() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    try lab.write("", to: "fail-add")
    try lab.write("", to: "fail-add-json")
    let entry = try #require(try lab.saved())

    let result = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )

    guard case .lost(3, let copy) = result else {
        Issue.record("Expected a saved copy, got \(result)")
        return
    }
    #expect(try Data(contentsOf: copy) == entry.json)
    let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions]
    #expect(mode as? Int == 0o600)
}

@Test func claudeConnectLeavesTheEntryWhenRemovingFails() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    try lab.write("", to: "fail-remove")

    let result = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )

    #expect(result == .restored(3, copy: nil))
    #expect(lab.calls == ["remove"])
    #expect(lab.copies.isEmpty)
}

@Test func claudeConnectReportsAFailedFirstAdd() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write("", to: "fail-add")

    #expect(lab.setup.connect(using: lab.claude, environment: lab.environment) == .failed(3))
    #expect(lab.calls == ["add"])
}

@Test(arguments: ["{", "[]", #"{"mcpServers":[]}"#, #"{"mcpServers":{"recall":7}}"#])
func claudeConnectChangesNothingWhenSettingsAreUnreadable(_ config: String) throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(config, to: ".claude.json")

    let result = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )

    #expect(result == .unreadable)
    #expect(lab.calls.isEmpty)
}

@Test func claudeConnectComparesTheDataFolderAndVariables() throws {
    let lab = try Lab()
    defer { lab.clean() }
    func entry(_ env: [String: String]) throws -> ClaudeEntry {
        let server: [String: Any] = ["command": lab.recall.path, "args": ["mcp"], "env": env]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["recall": server]])
        try data.write(to: lab.root.appendingPathComponent(".claude.json"))
        return try #require(try lab.saved())
    }
    let other = ClaudeSetup(recall: lab.recall, dataDirectory: URL(fileURLWithPath: "/Volumes/x/R"))
    let standard = RecallConfig.defaultDataDirectory.path

    #expect(lab.setup.matches(try entry([:])))
    #expect(lab.setup.matches(try entry(["RECALL_DATA_DIR": standard])))
    #expect(!other.matches(try entry([:])))
    let elsewhere = try entry(["RECALL_DATA_DIR": "/Volumes/x/R"])
    #expect(other.matches(elsewhere))
    #expect(!lab.setup.matches(elsewhere))
    let extra = try entry(["TOKEN": "sekret"])
    #expect(!lab.setup.matches(extra))
    #expect(extra.summary.contains("sets TOKEN"))
    #expect(!extra.summary.contains("sekret"))
}

@Test func claudeSettingsAreFoundWhereClaudeKeepsThem() throws {
    let lab = try Lab()
    defer { lab.clean() }
    let moved = ["HOME": "/nowhere", "CLAUDE_CONFIG_DIR": lab.root.path]

    #expect(ClaudeEntry.configFile(environment: ["HOME": "/h"]).path == "/h/.claude.json")
    #expect(ClaudeEntry.configFile(environment: moved).lastPathComponent == ".claude.json")
    try lab.write("", to: ".config.json")
    #expect(ClaudeEntry.configFile(environment: moved).lastPathComponent == ".claude.json")
    try lab.write("{}", to: ".config.json")
    #expect(ClaudeEntry.configFile(environment: moved).lastPathComponent == ".config.json")
}

@Test func claudeImageSetupFollowsTheSameRules() throws {
    let lab = try Lab()
    defer { lab.clean() }
    let name = VisualLaunch.serverName
    let launch = lab.launch
    try lab.write(lab.server(launch.command, launch.arguments, name: name), to: "added.json")
    try lab.write(lab.server("/other/recall", ["mcp-visual"], name: name), to: ".claude.json")
    let entry = try #require(try lab.saved(name))

    let refused = launch.connectClaude(using: lab.claude, environment: lab.environment)
    #expect(refused == .different(entry))
    #expect(lab.calls.isEmpty)

    try lab.write("", to: "fail-add")
    let failed = launch.connectClaude(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )
    #expect(failed == .restored(3, copy: nil))
    #expect(try lab.saved(name) == entry)

    try FileManager.default.removeItem(at: lab.root.appendingPathComponent("fail-add"))
    let replaced = launch.connectClaude(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )
    #expect(replaced == .added)
    #expect(
        launch.connectClaude(using: lab.claude, environment: lab.environment) == .alreadyConnected
    )
}

@Test func claudeConnectKeepsTheCopyWhenSomethingElseIsThereAfterwards() throws {
    let lab = try Lab()
    defer { lab.clean() }
    try lab.write(custom, to: ".claude.json")
    try lab.write(lab.server("/surprise", []), to: "added.json")
    let entry = try #require(try lab.saved())

    let result = lab.setup.connect(
        using: lab.claude,
        environment: lab.environment,
        mayReplace: { _ in true }
    )

    let copy = try #require(lab.copies.first)
    guard case .restored(0, .some(let kept)) = result else {
        Issue.record("Expected a kept copy, got \(result)")
        return
    }
    #expect(kept.lastPathComponent == copy.lastPathComponent)
    #expect(try Data(contentsOf: copy) == entry.json)
}

import ArgumentParser
import Foundation
import RecallKit
import Testing

@testable import RecallCLI

private let recall = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall")

private struct Lab {
    let root: URL
    let config: URL
    let settings: URL

    init(_ entry: String, name: String = "recall") throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("recall-connect-claude-\(UUID().uuidString)")
        config = root.appendingPathComponent(".claude.json")
        settings = root.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{\"mcpServers\":{\"\(name)\":\(entry)}}".utf8).write(to: config)
        let script = """
            #!/bin/sh
            config="$HOME/.claude.json"
            echo "$*" >> "$HOME/calls"
            case "$2" in
            remove) echo '{}' > "$config" ;;
            add) cp "$HOME/added.json" "$config" ;;
            esac
            """
        let claude = root.appendingPathComponent("claude")
        try Data(script.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    }

    var environment: [String: String] { ["HOME": root.path, "PATH": root.path + ":/bin"] }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func willAdd(_ command: String, _ arguments: [String], name: String, env: [String: String])
        throws
    {
        let entry: [String: Any] = ["command": command, "args": arguments, "env": env]
        try JSONSerialization.data(withJSONObject: ["mcpServers": [name: entry]])
            .write(to: root.appendingPathComponent("added.json"))
    }

    func connect(_ arguments: [String] = []) throws {
        try ConnectCommand.parse(arguments + ["--data-dir", root.path])
            .connectClaude(recall: recall, environment: environment, home: root)
    }

    var calls: String { text(root.appendingPathComponent("calls")) }

    func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
}

@Test func connectReplacesADifferentClaudeEntryOnlyWithReplace() throws {
    let lab = try Lab(#"{"command":"/mine","args":[]}"#)
    defer { lab.clean() }
    let env = ["RECALL_DATA_DIR": lab.root.path]
    try lab.willAdd(recall.path, ["mcp"], name: "recall", env: env)
    let before = lab.text(lab.config)

    #expect(throws: ExitCode.self) { try lab.connect() }
    #expect(lab.text(lab.config) == before)
    #expect(!FileManager.default.fileExists(atPath: lab.settings.path))

    try lab.connect(["--replace"])
    #expect(!lab.text(lab.config).contains("/mine"))
    #expect(lab.text(lab.settings).contains("hook session-start"))
    try lab.connect()
}

@Test func connectStillTurnsThePromptHookOffBesideADifferentEntry() throws {
    let lab = try Lab(#"{"command":"/mine","args":[]}"#)
    defer { lab.clean() }
    let setup = ClaudeSetup(recall: recall, dataDirectory: lab.root)
    let mine = #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"mine"}]}]}}"#
    try Data(mine.utf8).write(to: lab.settings)
    try setup.installHook(in: lab.settings, promptHook: true)

    #expect(throws: ExitCode.self) { try lab.connect(["--prompt-hook"]) }
    #expect(lab.text(lab.settings).contains("hook prompt-submit"))

    #expect(throws: ExitCode.self) { try lab.connect() }
    let after = lab.text(lab.settings)
    #expect(!after.contains("hook prompt-submit"))
    #expect(after.contains("hook session-start"))
    #expect(after.contains("\"mine\""))
    #expect(try !ClaudeSetup.removePromptHook(in: lab.settings))

    try setup.installHook(in: lab.settings, promptHook: true)
    try Data("{".utf8).write(to: lab.config)
    #expect(throws: ExitCode.self) { try lab.connect() }
    #expect(!lab.text(lab.settings).contains("hook prompt-submit"))
    #expect(lab.text(lab.config) == "{")

    let empty = Data(#"{"hooks":{"UserPromptSubmit":[{"hooks":[]}]}}"#.utf8)
    try empty.write(to: lab.settings)
    #expect(try !ClaudeSetup.removePromptHook(in: lab.settings))
    #expect(try Data(contentsOf: lab.settings) == empty)
}

@Test func connectVisualReplacesADifferentClaudeEntryOnlyWithReplace() throws {
    let lab = try Lab(#"{"command":"/mine","args":[]}"#, name: VisualLaunch.serverName)
    defer { lab.clean() }
    let data = lab.root.appendingPathComponent("data")
    let registration = try VisualRegistrations(dataDirectory: data)
        .register(.claudeCode, now: Date())
    let launch = VisualLaunch(recall: recall, dataDirectory: data, registration: registration)
    try lab.willAdd(launch.command, launch.arguments, name: VisualLaunch.serverName, env: [:])
    func run(_ extra: [String]) throws {
        try ConnectCommand.parse(["--visual", "--data-dir", data.path] + extra).runVisual(
            .claudeCode,
            recall: recall,
            relay: true,
            path: lab.root.path,
            environment: lab.environment,
            signedForImages: { true }
        )
    }

    #expect(throws: ExitCode.self) { try run([]) }
    #expect(lab.text(lab.config).contains("/mine"))
    try run(["--replace"])
    #expect(!lab.text(lab.config).contains("/mine"))
    try run([])
}

@Test func connectNotesSayWhatHappenedToTheOldEntry() {
    let copy = URL(fileURLWithPath: "/h/it's/copy.json")
    func note(_ result: ClaudeConnection) -> String {
        ConnectCommand.connectionNote(result, name: "recall", command: "sample")
    }
    #expect(note(.restored(1, copy: nil)).contains("your old one is still there"))
    #expect(note(.restored(0, copy: copy)).contains("saved in /h/it's/copy.json"))
    #expect(!note(.restored(0, copy: copy)).contains("still there"))
    #expect(
        note(.lost(1, copy: copy)).hasSuffix(
            #"claude mcp add-json --scope user recall "$(cat '/h/it'\''s/copy.json')""#
        )
    )
    #expect(note(.unreadable).contains("left alone"))
}

private struct VisualLab {
    let lab: Lab
    let data: URL
    let store: VisualRegistrations

    init(_ entry: String = #"{"command":"/mine","args":[]}"#) throws {
        lab = try Lab(entry, name: VisualLaunch.serverName)
        data = lab.root.appendingPathComponent("data")
        store = VisualRegistrations(dataDirectory: data)
    }

    func launch(
        _ registration: VisualRegistration,
        recall command: URL = recall,
        data folder: URL? = nil
    ) -> VisualLaunch {
        VisualLaunch(
            recall: command,
            dataDirectory: folder ?? data,
            registration: registration
        )
    }

    func save(_ launch: VisualLaunch, extra: [String: Any] = [:]) throws {
        var entry: [String: Any] = [
            "type": "stdio", "command": launch.command, "args": launch.arguments,
            "env": [String: String](),
        ]
        entry.merge(extra) { _, new in new }
        try JSONSerialization.data(
            withJSONObject: ["mcpServers": [VisualLaunch.serverName: entry]]
        ).write(to: lab.config)
    }

    func run(_ extra: [String] = [], path: String? = nil) throws {
        try ConnectCommand.parse(["--visual", "--data-dir", data.path] + extra).runVisual(
            .claudeCode,
            recall: recall,
            relay: true,
            path: path ?? lab.root.path,
            environment: lab.environment,
            signedForImages: { true }
        )
    }

    var entry: String { lab.text(lab.config) }
}

@Test(arguments: [true, false])
func revokeLeavesACustomClaudeEntryAlone(_ registered: Bool) throws {
    let visual = try VisualLab()
    defer { visual.lab.clean() }
    if registered { _ = try visual.store.register(.claudeCode, now: Date()) }
    let before = visual.entry

    try visual.run(["--revoke"])

    #expect(visual.entry == before)
    #expect(try visual.store.registration(for: .claudeCode) == nil)
}

@Test(arguments: [true, false])
func revokeRemovesRecallsOwnClaudeEntry(_ current: Bool) throws {
    let visual = try VisualLab()
    defer { visual.lab.clean() }
    let first = try visual.store.register(.claudeCode, now: Date())
    try visual.save(visual.launch(first))
    if !current { try visual.store.revoke(.claudeCode) }

    try visual.run(["--revoke"])

    #expect(visual.lab.calls == "mcp remove --scope user recall-visual\n")
    #expect(!visual.entry.contains(VisualLaunch.serverName))
    #expect(try visual.store.registration(for: .claudeCode) == nil)
}

@Test func revokeEndsTheRegistrationWhenClaudeCannotBeCleanedUp() throws {
    let visual = try VisualLab()
    defer { visual.lab.clean() }
    _ = try visual.store.register(.claudeCode, now: Date())
    try Data("{".utf8).write(to: visual.lab.config)
    try visual.run(["--revoke"])
    #expect(visual.entry == "{")
    #expect(try visual.store.registration(for: .claudeCode) == nil)

    let next = try visual.store.register(.claudeCode, now: Date())
    try visual.save(visual.launch(next))
    try visual.run(["--revoke"], path: "/nowhere")
    #expect(visual.entry.contains(VisualLaunch.serverName))
    #expect(try visual.store.registration(for: .claudeCode) == nil)

    _ = try visual.store.register(.claudeCode, now: Date())
    try Data("#!/bin/sh\nexit 1\n".utf8)
        .write(to: visual.lab.root.appendingPathComponent("claude"))
    try visual.run(["--revoke"])
    #expect(visual.entry.contains(VisualLaunch.serverName))
    #expect(try visual.store.registration(for: .claudeCode) == nil)
}

@Test func reconnectUpdatesRecallsOwnEntryAfterImagesWereTurnedOff() throws {
    let visual = try VisualLab()
    defer { visual.lab.clean() }
    let old = try visual.store.register(.claudeCode, now: Date())
    try visual.save(visual.launch(old))
    try visual.store.revoke(.claudeCode)
    let failing = """
        #!/bin/sh
        config="$HOME/.claude.json"
        echo "$*" >> "$HOME/calls"
        case "$2" in
        remove) echo '{}' > "$config" ;;
        add) exit 1 ;;
        add-json) printf '{"mcpServers":{"%s":%s}}' "$5" "$6" > "$config" ;;
        esac
        """
    try Data(failing.utf8).write(to: visual.lab.root.appendingPathComponent("claude"))
    let before = try ClaudeEntry.saved(
        VisualLaunch.serverName,
        environment: visual.lab.environment
    )

    #expect(throws: ExitCode.self) { try visual.run() }
    #expect(visual.lab.calls.hasPrefix("mcp remove --scope user recall-visual\nmcp add "))
    #expect(visual.lab.calls.contains("mcp add-json --scope user recall-visual "))
    #expect(
        try ClaudeEntry.saved(VisualLaunch.serverName, environment: visual.lab.environment)
            == before
    )

    let script = """
        #!/bin/sh
        config="$HOME/.claude.json"
        case "$2" in
        remove) echo '{}' > "$config" ;;
        add) printf '{"mcpServers":{"%s":{"command":"%s","args":["%s","%s","%s","%s","%s"]}}}' \\
            "$5" "$7" "$8" "$9" "${10}" "${11}" "${12}" > "$config" ;;
        esac
        """
    try Data(script.utf8).write(to: visual.lab.root.appendingPathComponent("claude"))
    try visual.run()
    let fresh = try #require(try visual.store.registration(for: .claudeCode))
    #expect(fresh.id != old.id)
    #expect(visual.entry.contains(fresh.id.uuidString))
    #expect(!visual.entry.contains(old.id.uuidString))
}

@Test(arguments: ["path", "folder", "variable", "setting", "id"])
func anEntryRecallDidNotSetUpNeedsReplace(_ difference: String) throws {
    let visual = try VisualLab()
    defer { visual.lab.clean() }
    let old = try visual.store.register(.claudeCode, now: Date())
    try visual.store.revoke(.claudeCode)
    let launch = visual.launch(old)
    switch difference {
    case "path":
        try visual.save(visual.launch(old, recall: URL(fileURLWithPath: "/other/recall")))
    case "folder":
        try visual.save(visual.launch(old, data: URL(fileURLWithPath: "/other/data")))
    case "variable":
        try visual.save(launch, extra: ["env": ["TOKEN": "sample"]])
    case "setting":
        try visual.save(launch, extra: ["timeout": 5])
    default:
        try visual.save(launch, extra: ["args": Array(launch.arguments.dropLast()) + ["mine"]])
    }
    let before = visual.entry

    #expect(throws: ExitCode.self) { try visual.run() }
    #expect(visual.entry == before)
    #expect(try visual.store.registration(for: .claudeCode) == nil)
    try visual.run(["--revoke"])
    #expect(visual.entry == before)
}

@Test func revokeNotesSayWhatHappenedToTheClaudeEntry() {
    #expect(ConnectCommand.claudeCleanupNote(.removed).hasPrefix("Removed recall-visual"))
    #expect(ConnectCommand.claudeCleanupNote(.notListed).contains("no recall-visual entry"))
    #expect(ConnectCommand.claudeCleanupNote(.unreadable).contains("left alone"))
    #expect(ConnectCommand.claudeCleanupNote(.failed).contains("claude mcp remove"))
}

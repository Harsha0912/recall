import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallCLI

@Test func connectIsRegistered() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("connect"))
}

@Test func connectFindsTheFirstClaudeOnThePath() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-connect-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let empty = root.appendingPathComponent("empty")
    let notRunnable = root.appendingPathComponent("plain")
    let bin = root.appendingPathComponent("bin")
    for folder in [empty, notRunnable, bin] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data().write(to: notRunnable.appendingPathComponent("claude"))
    let claude = bin.appendingPathComponent("claude")
    try Data("#!/bin/sh\n".utf8).write(to: claude)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

    let path = [empty, notRunnable, bin].map(\.path).joined(separator: ":")

    #expect(ConnectCommand.findClaude(path: path)?.path == claude.path)
    #expect(ConnectCommand.findClaude(path: empty.path) == nil)
    #expect(ConnectCommand.findClaude(path: nil) == nil)
}

@Test func connectRegistersRecallNotTheAppItIsBundledIn() {
    let app = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/RecallApp")
    let built = URL(fileURLWithPath: "/Users/a/recall/.build/release/recall")

    #expect(
        ConnectCommand.recall(beside: app)?.path == "/Applications/Recall.app/Contents/MacOS/recall"
    )
    #expect(ConnectCommand.recall(beside: built)?.path == built.path)
    #expect(ConnectCommand.recall(beside: nil) == nil)
}

@Test func connectKnowsTheRecallInsideTheApp() {
    let inside = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall")
    let built = URL(fileURLWithPath: "/Users/a/recall/.build/release/recall")

    #expect(ConnectCommand.isInsideApp(inside))
    #expect(!ConnectCommand.isInsideApp(built))
}

@Test func connectPassesTheSameArgumentsTheCommandShows() {
    let recall = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall")
    let standard = ClaudeSetup(recall: recall, dataDirectory: RecallConfig.defaultDataDirectory)
    let other = ClaudeSetup(recall: recall, dataDirectory: URL(fileURLWithPath: "/Volumes/x/R"))

    #expect(
        standard.arguments == ["mcp", "add", "--scope", "user", "recall", "--", recall.path, "mcp"]
    )
    #expect(
        other.arguments
            == [
                "mcp", "add", "--scope", "user", "recall", "-e", "RECALL_DATA_DIR=/Volumes/x/R",
                "--", recall.path, "mcp",
            ]
    )
}

@Test func theAppLooksForClaudeOnThePathThenInTheUsualFolders() {
    let home = URL(fileURLWithPath: "/Users/a")
    let folders = ClaudeSetup.usualFolders(path: "/usr/bin:/bin", home: home)

    #expect(
        folders == [
            "/usr/bin", "/bin", "/Users/a/.local/bin", "/Users/a/.claude/local",
            "/opt/homebrew/bin", "/usr/local/bin",
        ]
    )
    #expect(ClaudeSetup.usualFolders(path: nil, home: home).first == "/Users/a/.local/bin")
}

@Test func promptHookIsOffUnlessAskedForAndOnlyForClaude() throws {
    let plain = try #require(try RecallCommand.parseAsRoot(["connect"]) as? ConnectCommand)
    let asked = try #require(
        try RecallCommand.parseAsRoot(["connect", "--prompt-hook"]) as? ConnectCommand
    )

    #expect(!plain.promptHook)
    #expect(asked.promptHook)
    #expect(throws: (any Error).self) {
        try RecallCommand.parseAsRoot(["connect", "--client", "codex", "--prompt-hook"])
    }
    #expect(ConnectCommand.promptHookNote(true).contains("without --prompt-hook to remove"))
    #expect(ConnectCommand.promptHookNote(false).contains("Add --prompt-hook"))
    #expect(ConnectCommand.hooksNotAddedNote(false).contains("hook may still be on"))
    #expect(ConnectCommand.hooksNotAddedNote(true) == "The MCP tools still work.")
}

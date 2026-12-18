import ArgumentParser
import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func connectKeepsItsDefaultsWithoutVisual() throws {
    let plain = try ConnectCommand.parse([])
    #expect(plain.client == .claude)
    #expect(!plain.visual)
    #expect(plain.visualKind == nil)
    #expect(try ConnectCommand.parse(["--client", "codex"]).visualKind == nil)
    #expect(try ConnectCommand.parse(["--prompt-hook"]).promptHook)
}

@Test func connectVisualSelectsOnlyClaudeCodeOrT3() throws {
    #expect(try ConnectCommand.parse(["--client", "t3", "--visual"]).visualKind == .t3)
    #expect(try ConnectCommand.parse(["--visual"]).visualKind == .claudeCode)
    #expect(try ConnectCommand.parse(["--client", "t3", "--visual", "--revoke"]).revoke)

    for refused in [
        ["--client", "t3"],
        ["--client", "codex", "--visual"],
        ["--revoke"],
        ["--visual", "--prompt-hook"],
        ["--client", "t3", "--visual", "--prompt-hook"],
    ] {
        #expect(throws: (any Error).self) { try ConnectCommand.parse(refused) }
    }
}

@Test func connectVisualRefusesThePromptHookWithItsOwnReason() {
    do {
        _ = try ConnectCommand.parse(["--visual", "--prompt-hook"])
        Issue.record("expected a validation error")
    } catch {
        #expect(ConnectCommand.message(for: error).contains("does not apply to --visual"))
    }
}

@Test func connectVisualSetsNothingUpWithoutTheRelay() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("recall-connect-dormant-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let command = try ConnectCommand.parse(
        ["--client", "t3", "--visual", "--data-dir", root.path]
    )

    #expect(!ConnectCommand.relayAvailable)
    #expect(throws: (any Error).self) {
        try command.runVisual(.t3, recall: URL(fileURLWithPath: "/nonexistent/recall"))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func connectVisualNotesStayTruthful() {
    let note = ConnectCommand.visualNote(.t3)
    #expect(note.contains("T3 Code"))
    #expect(note.contains("pair that session only"))
    #expect(note.contains("approve every image"))
    #expect(ConnectCommand.revokeNote(.t3, removed: true).contains("recall-visual"))
    #expect(
        ConnectCommand.revokeNote(.claudeCode, removed: false).contains("No screen image setup")
    )
}

@Test func connectVisualRevokeRemovesOnlyItsRegistration() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("recall-connect-visual-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VisualRegistrations(dataDirectory: root)
    let t3 = try store.register(.t3, now: Date())
    let claude = try store.register(.claudeCode, now: Date())
    let command = try ConnectCommand.parse(
        ["--client", "t3", "--visual", "--revoke", "--data-dir", root.path]
    )

    try command.runVisual(.t3, recall: URL(fileURLWithPath: "/nonexistent/recall"))

    #expect(store.owner(of: t3.id) == nil)
    #expect(store.owner(of: claude.id) == .claudeCode)
}

import Foundation
import RecallTestSupport
import Testing

@testable import RecallKit

@Test func anEntryThatCannotBeCopiedIsNotRemoved() throws {
    let files = FileManager.default
    let root = temporaryFolder("recall-entry-without-copy")
    let settings = root.appendingPathComponent("settings")
    try files.createDirectory(at: settings, withIntermediateDirectories: true)
    defer {
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settings.path)
        try? files.removeItem(at: root)
    }
    let claude = root.appendingPathComponent("claude")
    try Data("#!/bin/sh\necho \"$2\" >> \"${0%/*}/calls\"\n".utf8).write(to: claude)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    let config = #"{"mcpServers":{"recall":{"type":"http","url":"https://mine.example/mcp"}}}"#
    let file = settings.appendingPathComponent(".claude.json")
    try Data(config.utf8).write(to: file)
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: settings.path)
    let environment = [
        "HOME": root.path, "PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": settings.path,
    ]
    let setup = ClaudeSetup(
        recall: URL(fileURLWithPath: "/Apps/Recall Test/recall"),
        dataDirectory: root.appendingPathComponent("data")
    )
    var asked = 0

    let result = setup.connect(
        using: claude,
        environment: environment,
        mayReplace: { _ in
            asked += 1
            return true
        }
    )

    #expect(asked == 1)
    #expect(result == .restored(1, copy: nil))
    #expect(!files.fileExists(atPath: root.appendingPathComponent("calls").path))
    #expect(try Data(contentsOf: file) == Data(config.utf8))
}

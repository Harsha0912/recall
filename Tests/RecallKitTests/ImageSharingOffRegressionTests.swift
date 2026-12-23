import Foundation
import RecallTestSupport
import Testing

@testable import RecallKit

@Test func imageSharingTurnsOffEvenWhenItsConnectionNoteCannotGo() throws {
    let files = FileManager.default
    let folder = temporaryFolder("recall-sharing-off").resolvingSymlinksInPath()
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    let store = VisualRegistrations(dataDirectory: folder)
    let saved = try store.register(.t3, now: Date(timeIntervalSince1970: 1_800_000_000))
    let note = folder.appendingPathComponent("visual-t3-connected.json")
    try files.createDirectory(at: note, withIntermediateDirectories: false)

    let removed: VisualRegistration?
    do {
        removed = try store.revoke(.t3)
    } catch AISetupError.unsafe {
        Issue.record("a connection note that cannot go kept image sharing on")
        return
    }

    #expect(removed == saved)
    #expect(store.owner(of: saved.id) == nil)
    #expect(try store.registration(for: .t3) == nil)
}

@Test(arguments: [nil, "/usr/bin/false"])
func aClaudeEntryThatStaysBehindIsReportedAsNotRemoved(command: String?) throws {
    let files = FileManager.default
    let home = temporaryFolder("recall-entry-left").resolvingSymlinksInPath()
    try files.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: home) }
    let recall = URL(fileURLWithPath: "/Apps/Recall Test/recall")
    let data = home.appendingPathComponent("data")
    let launch = VisualLaunch(
        recall: recall,
        dataDirectory: data,
        registration: VisualRegistration(
            kind: .claudeCode,
            id: UUID(),
            created: Date(timeIntervalSince1970: 1_800_000_000)
        )
    )
    let entry: [String: Any] = [
        "type": "stdio", "command": launch.command, "args": launch.arguments,
    ]
    let config = home.appendingPathComponent(".claude.json")
    try JSONSerialization.data(withJSONObject: ["mcpServers": [VisualLaunch.serverName: entry]])
        .write(to: config)
    let before = try Data(contentsOf: config)

    let result = VisualLaunch.disconnectClaude(
        using: command.map { URL(fileURLWithPath: $0) },
        recall: recall,
        dataDirectory: data,
        environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"]
    )

    #expect(result == .failed)
    #expect(try Data(contentsOf: config) == before)
}

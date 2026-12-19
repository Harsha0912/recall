import Foundation
import RecallKit
import Testing

@testable import RecallCLI

private func dataFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("quit-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

@Test func recallQuitAsksOpenConnectionsToCloseEvenWithoutTheApp() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let lease = try RecallSessions.register(.mcp, in: data)
    defer { lease.end() }

    try QuitCommand.parse(["--data-dir", data.path, "--wait", "0"]).run()

    #expect(RecallSessions.activeStop(in: data)?.reason == .quit)
    let drain = RecallSessions.waitForDrain(in: data, timeout: 0)
    #expect(drain == .remaining([lease.record]))
    #expect(SessionLines.drained(drain, before: 1) == "AI connections not closed yet: 1.")
}

@Test func recallQuitAppOnlyLeavesConnectionsOpen() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let lease = try RecallSessions.register(.mcp, in: data)
    defer { lease.end() }

    let command = try QuitCommand.parse(["--data-dir", data.path, "--app-only", "--wait", "0"])
    try command.run()

    #expect(command.appOnly)
    #expect(RecallSessions.activeStop(in: data) == nil)
    #expect(RecallSessions.live(in: data) == [lease.record])
}

@Test func quitLinesNameHowManyConnectionsClosed() throws {
    #expect(try !QuitCommand.parse([]).appOnly)
    #expect(SessionLines.drained(.drained, before: 0) == nil)
    #expect(SessionLines.drained(.drained, before: 2) == "AI connections closed: 2.")
}

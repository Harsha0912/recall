import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallServer

private func send(_ server: MCPServer, _ message: String) async {
    _ = await server.handle(Data(message.utf8))
}

private let initialize =
    #"{"jsonrpc":"2.0","id":1,"method":"initialize","#
    + #""params":{"clientInfo":{"name":"claude-code"}}}"#
private let toolCall =
    #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_current_context"}}"#

@Test func theServerRemembersWhoConnectedAndWhenTheyLastAsked() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let connected = Date(timeIntervalSince1970: 1_800_000_000)
    let clock = TestClock(connected)
    let server = MCPServer(
        nothingRecordedIn: folder,
        activity: MCPActivity(dataDirectory: folder, now: { clock.now })
    )

    await send(server, initialize)
    let afterConnect = try #require(try ClaudeStatusFile.read(in: folder))
    clock.now = connected.addingTimeInterval(90)
    await send(server, toolCall)
    let afterCall = try #require(try ClaudeStatusFile.read(in: folder))

    #expect(afterConnect == ClaudeStatus(client: "claude-code", connectedAt: connected))
    #expect(afterCall.lastCallAt == connected.addingTimeInterval(90))
    #expect(afterCall.client == "claude-code")
    let tally = try #require(afterCall.receipt?.tools["get_current_context"])
    #expect(tally.calls == 1)
    #expect(tally.bytes > 0)
}

@Test func twoServersAddToOneReceiptAndReconnectingKeepsIt() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let desktop = MCPServer(nothingRecordedIn: folder, activity: MCPActivity(dataDirectory: folder))
    let code = MCPServer(nothingRecordedIn: folder, activity: MCPActivity(dataDirectory: folder))

    await send(desktop, toolCall)
    await send(code, toolCall)
    await send(desktop, initialize)

    let status = try #require(try ClaudeStatusFile.read(in: folder))
    #expect(status.receipt?.calls == 2)
}

@Test func aToolCallBeforeInitializeStillCounts() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = MCPServer(nothingRecordedIn: folder, activity: MCPActivity(dataDirectory: folder))

    await send(server, toolCall)

    let status = try #require(try ClaudeStatusFile.read(in: folder))
    #expect(status.client == ClaudeStatus.unknownClient)
    #expect(status.lastCallAt != nil)
}

@Test func aServerWithoutActivityWritesNothing() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = MCPServer(nothingRecordedIn: folder)

    await send(server, initialize)
    await send(server, toolCall)

    #expect(try ClaudeStatusFile.read(in: folder) == nil)
}

@Test(arguments: [
    ("claude-code", "claude-code"),
    ("  Claude\u{1B}[31m Desktop\n", "Claude[31m Desktop"),
    ("", ClaudeStatus.unknownClient),
    (String(repeating: "a", count: 200), String(repeating: "a", count: 80)),
])
func clientNamesAreSafeToPrint(raw: String, expected: String) {
    #expect(ClaudeStatus.clientName(raw) == expected)
}

private final class TestClock: @unchecked Sendable {
    var now: Date

    init(_ now: Date) {
        self.now = now
    }
}

@Test func aiAppsReceiptNeedsMatchingInitializationAndNoToolCall() async throws {
    let folder = temporaryFolder().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: folder) }
    let registration = UUID()
    let owner = folder.appendingPathComponent("mcp-claudeDesktop.json")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(registration).write(to: owner)
    let receipt = folder.appendingPathComponent("mcp-claudeDesktop-initialized.json")
    let activity = MCPActivity(dataDirectory: folder, registration: registration)
    let server = MCPServer(nothingRecordedIn: folder, activity: activity)
    let initialized = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
    let desktop = initialize.replacingOccurrences(of: "claude-code", with: "claude-ai")
    await send(server, initialized)
    await send(server, initialize)
    await send(server, initialized)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))

    let abandoned = MCPServer(nothingRecordedIn: folder, activity: activity)
    await send(abandoned, desktop)
    await send(server, initialized)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))
    let legacy = try #require(try ClaudeStatusFile.read(in: folder))
    #expect(legacy.client == "claude-ai")

    await send(server, desktop)
    await send(server, #"{"jsonrpc":"2.0","id":1,"method":"notifications/initialized"}"#)
    await send(server, #"{"method":"notifications/initialized"}"#)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))
    try JSONEncoder().encode(UUID()).write(to: owner)
    await send(server, initialized)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))

    try JSONEncoder().encode(registration).write(to: owner)
    await send(server, initialized)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))
    let reply = await server.handle(Data(desktop.utf8))
    #expect(reply != nil)
    #expect(!FileManager.default.fileExists(atPath: receipt.path))
    let notificationResponse = await server.handle(Data(initialized.utf8))
    #expect(notificationResponse == nil)
    let bytes = try Data(contentsOf: receipt)
    await send(server, initialized)
    #expect(try Data(contentsOf: receipt) == bytes)
    let status = try #require(try ClaudeStatusFile.read(in: folder))
    #expect(status.lastCallAt == nil)
    #expect(status.receipt == nil)
}

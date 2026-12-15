import Foundation
import RecallCore
import Testing

@testable import RecallServer

private let card = "4111 1111 1111 1111"
private let mask = "[REDACTED:card]"

private func promptText(_ server: MCPServer, _ params: String) async throws -> String {
    let message = #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":"# + params + "}"
    let reply = try #require(await server.handle(Data(message.utf8)))
    let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    let result = try #require(json["result"] as? [String: Any])
    let messages = try #require(result["messages"] as? [[String: Any]])
    let content = try #require(messages.first?["content"] as? [String: Any])
    return try #require(content["text"] as? String)
}

@Test func theCurrentContextMasksACardNumberStoredRaw() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-60),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Checkout \(card)",
            url: "https://shop.example/pay",
            text: "pay",
            source: .accessibility
        )
    )
    let server = MCPServer(queries: test.queries)

    let note = try test.queries.currentContext(QueryParameters([:], now: test.now))
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
        + #""params":{"name":"get_current_context","arguments":{}}}"#
    let reply = try #require(await server.handle(Data(message.utf8)))
    let tool = String(decoding: reply, as: UTF8.self)

    #expect(note.contains("Safari: Checkout \(mask)"))
    #expect(note.contains("Now: Safari: Checkout \(mask) (shop.example)"))
    #expect(!note.contains(card))
    #expect(tool.contains("Checkout \(mask)"))
    #expect(!tool.contains(card))
}

@Test func theStandupPromptMasksACardNumberInTheRecap() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let noon = try #require(
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12))
    )
    try test.database.moments.insert(
        Moment(
            timestamp: noon,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Paid with card \(card)",
            text: "pay",
            source: .accessibility
        )
    )
    let server = MCPServer(queries: test.queries)

    let text = try await promptText(
        server,
        #"{"name":"standup","arguments":{"date":"2026-11-28"}}"#
    )

    #expect(text.contains("- Safari: Paid with card \(mask)"))
    #expect(!text.contains(card))
}

@Test func theWeekPromptMasksACardNumberInAnAppName() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let today = Calendar.current.startOfDay(for: Date())
    try test.database.moments.insert(
        Moment(
            timestamp: today,
            appName: "Pay \(card)",
            bundleID: "com.example.pay",
            windowTitle: "Checkout",
            text: "pay",
            source: .accessibility,
            updatedAt: today.addingTimeInterval(600)
        )
    )
    let server = MCPServer(queries: test.queries)

    let text = try await promptText(server, #"{"name":"week"}"#)

    #expect(text.contains("Pay \(mask)"))
    #expect(!text.contains(card))
}

@Test func theNowPromptMasksACardNumberInAWindowTitle() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-60),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Checkout \(card)",
            url: "https://shop.example/pay",
            text: "pay",
            source: .accessibility
        )
    )
    let server = MCPServer(queries: test.queries)

    let text = try await promptText(server, #"{"name":"now"}"#)

    #expect(text.contains("Safari: Checkout \(mask)"))
    #expect(!text.contains(card))
}

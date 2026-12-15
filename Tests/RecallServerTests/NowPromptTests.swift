import Foundation
import Testing

@testable import RecallServer

private func getNow(_ server: MCPServer, _ arguments: String) async throws -> [String: Any] {
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","#
        + #""params":{"name":"now","arguments":"# + arguments + "}}"
    let reply = try #require(await server.handle(Data(message.utf8)))
    return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
}

private func text(_ reply: [String: Any]) throws -> String {
    let result = try #require(reply["result"] as? [String: Any])
    let messages = try #require(result["messages"] as? [[String: Any]])
    let content = try #require(messages.first?["content"] as? [String: Any])
    return try #require(content["text"] as? String)
}

@Test func theNowPromptGivesTheLast30MinutesByDefault() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let server = MCPServer(queries: test.queries)

    let reply = try await getNow(server, "{}")

    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["description"] as? String == "Last 30 minutes")
    let note = try text(reply)
    #expect(note.hasPrefix(MCPTools.nowAsk))
    #expect(note.contains("Last 30 minutes of windows and pages opened"))
    #expect(note.contains("Groceries"))
    #expect(!note.contains("milk eggs bread"))
}

@Test func theNowPromptTakes60Minutes() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let server = MCPServer(queries: test.queries)

    let reply = try await getNow(server, #"{"minutes":"60"}"#)

    #expect(try text(reply).contains("Last 60 minutes of windows and pages opened"))
}

@Test func theNowPromptRejects45Minutes() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let server = MCPServer(queries: test.queries)

    let reply = try await getNow(server, #"{"minutes":"45"}"#)

    #expect(reply["result"] == nil)
    let message = (reply["error"] as? [String: Any])?["message"] as? String
    #expect(message == "minutes must be 30, 60 or 120.")
}

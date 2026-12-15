import Foundation
import RecallCore
import Testing

@testable import RecallServer

private let hidingSafari = ShareFilter(bundleIDs: ["com.apple.Safari"])

private func screenSnippets(_ json: [String: Any]?) throws -> [String] {
    let results = try #require(json?["results"] as? [[String: Any]])
    return results.filter { $0["kind"] as? String == "screen" }
        .compactMap { $0["snippet"] as? String }
}

private func pageToken(_ test: TestServer) async throws -> String {
    let fragment = try #require(try test.server.searchPageURL()?.fragment)
    let ticket = String(fragment.dropFirst("ticket=".count))
    let body = try JSONSerialization.data(withJSONObject: ["ticket": ticket])
    let (status, json) = try await test.send("/v1/ui/session", method: "POST", body: body)
    #expect(status == 200)
    return try #require(json?["token"] as? String)
}

@Test func theServerTokenSearchLeavesOutAHiddenApp() async throws {
    let test = try await TestServer.start(claudeHidden: hidingSafari)
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/search?q=budget")

    #expect(status == 200)
    #expect(try screenSnippets(json).isEmpty)
}

@Test func theSearchPageStillFindsAHiddenApp() async throws {
    let test = try await TestServer.start(claudeHidden: hidingSafari)
    defer { test.stop() }
    let token = try await pageToken(test)

    let (status, json) = try await test.send("/v1/search?q=budget", token: token)

    #expect(status == 200)
    #expect(try screenSnippets(json) == ["quarterly **budget** review numbers"])
}

@Test func mcpOverHTTPLeavesOutAHiddenApp() async throws {
    let test = try await TestServer.start(claudeHidden: hidingSafari)
    defer { test.stop() }
    let call =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
        + #""params":{"name":"get_current_context","arguments":{}}}"#
    let message = Data(call.utf8)

    let reply = try await test.fetch("/mcp", method: "POST", token: test.token, body: message)

    let text = String(decoding: reply.body, as: UTF8.self)
    #expect(reply.status == 200)
    #expect(text.contains("Groceries"))
    #expect(!text.contains("Budget sheet"))
}

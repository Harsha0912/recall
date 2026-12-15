import Foundation
import RecallCore
import RecallStorage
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

private func seedFrames(_ test: TestServer) throws -> [Int64] {
    let segment = try test.database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/hidden.mov.enc",
            startedAt: test.now.addingTimeInterval(-1_800),
            endedAt: test.now,
            bytes: 1_000,
            width: 1_920,
            height: 1_080
        )
    )
    let segmentID = try #require(segment.id)
    let moments = try test.database.moments.moments(rowIDs: Array(1...10))
    let apps = ["com.apple.Safari", "com.apple.Notes", "none"]
    return try apps.enumerated().map { index, bundleID in
        let rowID = moments.first { $0.value.bundleID == bundleID }?.key
        let frame = try test.database.video.insertFrame(
            FrameRecord(
                capturedAt: test.now.addingTimeInterval(Double(index) * 100 - 500),
                displayID: 1,
                videoSegmentID: segmentID,
                offsetMilliseconds: index * 100_000,
                momentRowID: rowID
            )
        )
        return try #require(frame.id)
    }
}

private func frameIDs(_ json: [String: Any]?) throws -> [Int64] {
    let frames = try #require(json?["frames"] as? [[String: Any]])
    return frames.compactMap { ($0["id"] as? NSNumber)?.int64Value }
}

@Test func theServerTokenFramesLeaveOutAHiddenApp() async throws {
    let test = try await TestServer.start(claudeHidden: hidingSafari)
    defer { test.stop() }
    let ids = try seedFrames(test)

    let (status, json) = try await test.get("/v1/frames")
    let image = try await test.fetch("/v1/frame?id=\(ids[0])", token: test.token)

    #expect(status == 200)
    #expect(try frameIDs(json) == [ids[1]])
    #expect(image.status == 404)
}

@Test func theSearchPageStillListsAHiddenAppsFrames() async throws {
    let test = try await TestServer.start(claudeHidden: hidingSafari)
    defer { test.stop() }
    let ids = try seedFrames(test)
    let token = try await pageToken(test)

    let (status, json) = try await test.send("/v1/frames", token: token)

    #expect(status == 200)
    #expect(try frameIDs(json) == ids)
}

@Test func noHiddenAppsListsEveryFrame() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let ids = try seedFrames(test)

    let (status, json) = try await test.get("/v1/frames")

    #expect(status == 200)
    #expect(try frameIDs(json) == ids)
}

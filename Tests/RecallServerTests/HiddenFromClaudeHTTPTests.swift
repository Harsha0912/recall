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

@Test func runningServerReloadsHiddenAppsForFramesAndSearch() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let ids = try seedFrames(test)
    let token = try await pageToken(test)
    let config = test.folder.appendingPathComponent(UserSettings.fileName)
    let hidden = Data(#"{"claudeHiddenBundleIDs":["com.apple.Safari"]}"#.utf8)
    try hidden.write(to: config, options: .atomic)
    let (_, frames) = try await test.get("/v1/frames")
    #expect(try frameIDs(frames) == [ids[1]])
    let (_, search) = try await test.get("/v1/search?q=budget")
    #expect(try screenSnippets(search).isEmpty)
    let (_, personal) = try await test.send("/v1/frames", token: token)
    #expect(try frameIDs(personal) == ids)
    for invalid in ["{", #"{"captureIntervalSeconds":0}"#] {
        try Data(invalid.utf8).write(to: config, options: .atomic)
        let (status, _) = try await test.get("/v1/frames")
        #expect(status == 500)
        try FileManager.default.removeItem(at: config)
        let (_, retained) = try await test.get("/v1/frames")
        #expect(try frameIDs(retained) == [ids[1]])
    }
    try Data("{".utf8).write(to: config, options: .atomic)
    let (pauseStatus, _) = try await test.send(
        "/v1/control",
        method: "POST",
        token: test.token,
        body: Data(#"{"paused":true}"#.utf8)
    )
    #expect(pauseStatus == 200)
    #expect(try test.queries.recordingControl.read().paused)
    try Data("{}".utf8).write(to: config, options: .atomic)
    let (_, restored) = try await test.get("/v1/frames")
    #expect(try frameIDs(restored) == ids)
}

@Test func runningMCPReloadsHiddenAppsBetweenRequests() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let mcp = MCPServer(queries: test.queries)
    let config = test.folder.appendingPathComponent(UserSettings.fileName)
    let call =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
        + #""params":{"name":"get_current_context","arguments":{}}}"#
    for (settings, visible) in [
        ("{}", true), (#"{"claudeHiddenBundleIDs":["com.apple.Safari"]}"#, false), ("{}", true),
    ] {
        try Data(settings.utf8).write(to: config, options: .atomic)
        let reply = await mcp.handle(Data(call.utf8))
        let text = String(decoding: try #require(reply), as: UTF8.self)
        #expect(text.contains("Groceries"))
        #expect(text.contains("Budget sheet") == visible)
        if !visible {
            try Data(#"{"captureIntervalSeconds":0}"#.utf8).write(to: config, options: .atomic)
            let failed = await mcp.handle(Data(call.utf8))
            let message = String(decoding: try #require(failed), as: UTF8.self)
            #expect(message.contains("Cannot read the sharing settings."))
            #expect(!message.contains("Budget sheet"))
            try FileManager.default.removeItem(at: config)
            let retained = await mcp.handle(Data(call.utf8))
            let note = String(decoding: try #require(retained), as: UTF8.self)
            #expect(note.contains("Groceries"))
            #expect(!note.contains("Budget sheet"))
        }
    }
}

@Test func repeatedContextCopiesKeepTheirLastFilterWhenSettingsDisappear() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let sharing = ClaudeSharing()
    let config = test.folder.appendingPathComponent(UserSettings.fileName)
    try Data(#"{"claudeHiddenBundleIDs":["com.apple.Safari"]}"#.utf8)
        .write(to: config, options: .atomic)
    for _ in 0..<2 {
        let queries = RecallQueries(
            database: test.database,
            searcher: test.queries.searcher,
            control: test.queries.recordingControl,
            dataDirectory: test.folder
        )
        let filtered = try queries.refreshingClaudeFilter(using: sharing)
        let note = try filtered.currentContext(QueryParameters([:]))
        #expect(!note.contains("Budget sheet"))
        #expect(note.contains("Groceries"))
        if FileManager.default.fileExists(atPath: config.path) {
            try FileManager.default.removeItem(at: config)
        }
    }
}

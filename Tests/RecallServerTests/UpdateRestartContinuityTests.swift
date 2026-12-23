import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct GeneratedLaunch {
    let database: RecallDatabase
    let server: HTTPServer
    let port: UInt16

    static func open(
        _ folder: URL,
        keys: InMemoryKeyStore,
        port: UInt16
    ) async throws -> GeneratedLaunch {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        let queries = RecallQueries(
            database: database,
            searcher: KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder,
            mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
        )
        let server = HTTPServer(
            queries: queries,
            dataDirectory: folder,
            claudeHidden: ShareFilter(),
            lanes: .forOneTest()
        )
        var bound: UInt16?
        var failure: (any Error)?
        do {
            try await waitUntil("port \(port) to be free") {
                do {
                    bound = try await server.start(port: port)
                } catch {
                    failure = error
                }
                return bound != nil
            }
        } catch let error as WaitRanOut {
            if let failure { Issue.record(failure) }
            throw error
        }
        let started = try #require(bound)
        return GeneratedLaunch(database: database, server: server, port: started)
    }

    func insert(_ text: String, at offset: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_735_689_600 + offset),
                appName: "Editor",
                bundleID: "example.Editor",
                windowTitle: "Generated note",
                text: text,
                source: .accessibility
            )
        )
    }
}

private func request(
    _ port: UInt16,
    _ path: String,
    method: String = "GET",
    token: String?,
    body: Data? = nil
) async throws -> (status: Int, json: [String: Any]?) {
    let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.httpBody = body
    request.timeoutInterval = 300
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    return (status, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func snippets(_ json: [String: Any]?) -> [String] {
    ((json?["results"] as? [[String: Any]]) ?? []).compactMap { $0["snippet"] as? String }.sorted()
}

private func pageToken(_ launch: GeneratedLaunch) async throws -> String {
    let fragment = try #require(try launch.server.searchPageURL()?.fragment)
    let ticket = String(fragment.dropFirst("ticket=".count))
    let body = try JSONSerialization.data(withJSONObject: ["ticket": ticket])
    let reply = try await request(
        launch.port,
        "/v1/ui/session",
        method: "POST",
        token: nil,
        body: body
    )
    #expect(reply.status == 200)
    return try #require(reply.json?["token"] as? String)
}

@Test func historyAddressAndAuthSurviveTheRestartThatInstallsAnUpdate() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-update-restart-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    let control = RecordingControl(dataDirectory: folder)
    let paused = RecordingState(
        paused: true,
        pausedUntil: Date(timeIntervalSince1970: 1_900_000_000)
    )

    var port: UInt16 = 0
    var token = ""
    var before: [String] = []
    var stalePage = ""
    do {
        let old = try await GeneratedLaunch.open(folder, keys: keys, port: 0)
        try old.insert("Fix the checkout retry queue before release.", at: 0)
        try old.insert("Checkout totals look right on staging.", at: 60)
        try control.write(paused)
        port = old.port
        token = try #require(try ServerToken(dataDirectory: folder).read())
        let first = try await request(port, "/v1/search?q=checkout", token: token)
        #expect(first.status == 200)
        before = snippets(first.json)
        #expect(before.count == 2)
        stalePage = try await pageToken(old)
        old.server.stop()
    }

    let closed = await #expect(throws: URLError.self) {
        _ = try await request(port, "/v1/search?q=checkout", token: token)
    }
    #expect([.cannotConnectToHost, .networkConnectionLost].contains(closed?.code))

    let new = try await GeneratedLaunch.open(folder, keys: keys, port: port)
    defer { new.server.stop() }
    #expect(new.port == port)
    #expect(try ServerToken(dataDirectory: folder).read() == token)
    #expect(try control.read() == paused)

    let second = try await request(port, "/v1/search?q=checkout", token: token)
    #expect(second.status == 200)
    #expect(snippets(second.json) == before)

    try new.insert("Checkout follow-up after the update.", at: 120)
    let third = try await request(port, "/v1/search?q=checkout", token: token)
    #expect(snippets(third.json).count == 3)
    #expect(Set(before).isSubset(of: Set(snippets(third.json))))

    #expect(try await request(port, "/v1/search?q=checkout", token: stalePage).status == 401)
    #expect(try await request(port, "/v1/search?q=checkout", token: "stale-token").status == 401)
    #expect(try await request(port, "/v1/search?q=checkout", token: nil).status == 401)
    let fresh = try await pageToken(new)
    #expect(fresh != stalePage)
    #expect(try await request(port, "/v1/search?q=checkout", token: fresh).status == 200)

    let call = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
    let mcp = try await request(port, "/mcp", method: "POST", token: token, body: call)
    #expect(mcp.status == 200)
}

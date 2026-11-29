import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

/// A real server on a free loopback port, with a throwaway data folder and
/// a database that holds a few seeded moments and transcript segments.
///
/// Every test gets its own, so tests can run at the same time.
struct TestServer {
    let folder: URL
    let database: RecallDatabase
    let queries: RecallQueries
    let server: HTTPServer
    let port: UInt16
    let token: String
    let now = Date()

    static func start(allowedOrigins: [String] = []) async throws -> TestServer {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-server-tests-\(UUID().uuidString)")
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let queries = RecallQueries(
            database: database,
            searcher: KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
        let server = HTTPServer(
            queries: queries,
            dataDirectory: folder,
            allowedOrigins: allowedOrigins
        )
        let port = try await server.start(port: 0)
        let token = try ServerToken(dataDirectory: folder).loadOrCreate()
        let test = TestServer(
            folder: folder,
            database: database,
            queries: queries,
            server: server,
            port: port,
            token: token
        )
        try test.seed()
        return test
    }

    /// Two moments and two transcript segments in the last half hour.
    private func seed() throws {
        try database.moments.insert(
            Moment(
                timestamp: now.addingTimeInterval(-1_200),
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Budget sheet",
                url: "https://example.com/budget",
                text: "quarterly budget review numbers",
                source: .accessibility
            )
        )
        try database.moments.insert(
            Moment(
                timestamp: now.addingTimeInterval(-600),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Groceries",
                text: "milk eggs bread",
                source: .accessibility
            )
        )
        for (offset, speaker, text) in [
            (-900.0, "me", "let us talk about the budget"),
            (-300.0, "speaker 2", "the budget looks fine to me"),
        ] {
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: now.addingTimeInterval(offset),
                    endedAt: now.addingTimeInterval(offset + 5),
                    speaker: speaker,
                    text: text
                )
            )
        }
    }

    /// Sends a request with URLSession and returns the status and the
    /// decoded JSON body (nil when the body is empty or not JSON).
    func send(
        _ path: String,
        method: String = "GET",
        token: String? = nil,
        body: Data? = nil
    ) async throws -> (status: Int, json: [String: Any]?) {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (status, json)
    }

    /// `send` with the right token.
    func get(_ path: String) async throws -> (status: Int, json: [String: Any]?) {
        try await send(path, token: token)
    }

    func stop() {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }
}

import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

extension RequestLanes {
    static func forOneTest() -> RequestLanes {
        RequestLanes(
            turns: 4,
            quick: RequestThreads("test", limit: 4),
            questions: RequestThreads("test-questions", limit: 4)
        )
    }
}

enum TestLanes {
    static func make() -> RequestLanes {
        ProcessInfo.processInfo.environment["TRACE_SHARED"] == nil
            ? .forOneTest() : .shared
    }
}

struct TestServer {
    let folder: URL
    let database: RecallDatabase
    let queries: RecallQueries
    let server: HTTPServer
    let port: UInt16
    let token: String
    let mediaKey: Data
    let now = Date()

    static func start(
        allowedOrigins: [String] = [],
        claudeHidden: ShareFilter = ShareFilter(),
        lanes: RequestLanes = TestLanes.make()
    ) async throws -> TestServer {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-server-tests-\(UUID().uuidString)")
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let mediaKey = DatabaseKey.random()
        let queries = RecallQueries(
            database: database,
            searcher: KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder,
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(
                    dataDirectory: folder,
                    key: mediaKey,
                    playbackFolder: folder.appendingPathComponent("playback")
                )
            }
        )
        let server = HTTPServer(
            queries: queries,
            dataDirectory: folder,
            allowedOrigins: allowedOrigins,
            claudeHidden: claudeHidden,
            lanes: lanes
        )
        let port = try await server.start(port: 0)
        let token = try ServerToken(dataDirectory: folder).loadOrCreate()
        let test = TestServer(
            folder: folder,
            database: database,
            queries: queries,
            server: server,
            port: port,
            token: token,
            mediaKey: mediaKey
        )
        try test.seed()
        return test
    }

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

    @discardableResult
    func seedVideo(start: Date, displayID: UInt32 = 1) async -> [Date] {
        let folder = folder
        let key = mediaKey
        return await SyntheticVideo.record(
            database: database,
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(
                    dataDirectory: folder,
                    key: key,
                    playbackFolder: folder.appendingPathComponent("playback")
                )
            },
            dataDirectory: folder,
            start: start,
            displayID: displayID
        )
    }

    func fetch(
        _ path: String,
        method: String = "GET",
        token: String? = nil,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (status: Int, body: Data, headers: [String: String]) {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let session = URLSession(
            configuration: .ephemeral,
            delegate: NoRedirects(),
            delegateQueue: nil
        )
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        var fields: [String: String] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] {
            fields["\(name)".lowercased()] = "\(value)"
        }
        return (http?.statusCode ?? 0, data, fields)
    }

    func get(_ path: String) async throws -> (status: Int, json: [String: Any]?) {
        try await send(path, token: token)
    }

    func stop() {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

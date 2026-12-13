import Foundation
import Testing

@testable import RecallDrive

struct DriveLoopbackTests {
    private func request(_ url: URL, using session: URLSession, query: String, status: Int)
        async throws
    {
        let url = try #require(URL(string: url.absoluteString + "?" + query))
        let (body, response) = try await session.data(
            for: URLRequest(url: url, timeoutInterval: 3)
        )
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == status)
        #expect(http.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(http.value(forHTTPHeaderField: "Referrer-Policy") == "no-referrer")
        let page = String(decoding: body, as: UTF8.self)
        #expect(!page.contains("private"))
        if status == 200 { #expect(page.contains("history.replaceState")) }
    }

    private func signIn() async throws -> (URL, Task<(code: String, redirect: URL), Error>) {
        let (urls, sender) = AsyncStream<URL>.makeStream()
        let task = Task {
            defer { sender.finish() }
            return try await DriveLoopback(timeout: 60).code(state: "private-state") { url in
                sender.yield(url)
            }
        }
        var iterator = urls.makeAsyncIterator()
        let first = await iterator.next()
        let redirect = try #require(first)
        #expect(redirect.scheme == "http")
        #expect(redirect.host == "127.0.0.1")
        #expect((redirect.port ?? 0) > 0)
        #expect(redirect.query == nil)
        return (redirect, task)
    }

    @Test func ignoresMalformedAndForgedRequestsUntilValidCallback() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (url, task) = try await signIn()
        defer { task.cancel() }
        try await request(
            url.appending(path: "wrong"),
            using: session,
            query: "state=private-state&code=private",
            status: 400
        )
        for query in [
            "code=private", "state=other&code=private", "state=other&error=denied",
            "state=private-state&state=other&code=private",
            "state=private-state&code=private&code=again",
            "state=private-state&code=private&error=denied",
            "state=private-state&code=", "state=private-state&code=%00",
        ] {
            try await request(url, using: session, query: query, status: 400)
        }
        try await request(
            url,
            using: session,
            query: "state=private-state&code=private%2Fabc%2B&scope=a",
            status: 200
        )
        let grant = try await task.value
        #expect(grant.code == "private/abc+")
        #expect(grant.redirect == url)
    }

    @Test func denialIsSanitized() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (url, task) = try await signIn()
        defer { task.cancel() }
        try await request(
            url,
            using: session,
            query: "state=private-state&error=private-detail",
            status: 200
        )
        await #expect(throws: DriveLoopbackError.denied) { _ = try await task.value }
    }

    @Test func cancellationWhileWaiting() async throws {
        let (_, task) = try await signIn()
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func timeoutWhileWaiting() async {
        await #expect(throws: DriveLoopbackError.timedOut) {
            _ = try await DriveLoopback(timeout: 0.2).code(state: "private-state") { _ in }
        }
    }

    @Test func browserFailureIsSanitized() async {
        await #expect(throws: DriveLoopbackError.browser) {
            _ = try await DriveLoopback(timeout: 5).code(state: "private-state") { _ in
                throw NSError(domain: "private", code: 1)
            }
        }
    }
}

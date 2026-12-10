import Foundation
import Testing

@testable import RecallServer

@Test func theTokenIs256RandomBitsInAPrivateFile() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-token-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ServerToken(dataDirectory: folder)

    let token = try store.loadOrCreate()
    let again = try store.loadOrCreate()
    let rotated = try store.rotate()

    #expect(token.count == 64)
    #expect(token.allSatisfy { $0.isHexDigit })
    #expect(again == token)
    #expect(rotated != token)
    let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func tokenComparisonNeedsEveryByte() {
    #expect(RequestGuard.constantTimeEqual("abc123", "abc123"))
    #expect(!RequestGuard.constantTimeEqual("abc123", "abc124"))
    #expect(!RequestGuard.constantTimeEqual("abc", "abc123"))
}

@Test func theParserWaitsForTheWholeBody() {
    let head = "POST /v1/control HTTP/1.1\r\nHost: a\r\nContent-Length: 4\r\n\r\n"

    #expect(HTTPRequestParser.parse(Data("POST /v1/con".utf8)) == .incomplete)
    #expect(HTTPRequestParser.parse(Data((head + "ab").utf8)) == .incomplete)
    guard case .complete(let request) = HTTPRequestParser.parse(Data((head + "abcd").utf8)) else {
        Issue.record("expected a complete request")
        return
    }
    #expect(request.method == "POST")
    #expect(request.body == Data("abcd".utf8))
    #expect(request.headers["host"] == "a")
}

@Test func theParserDecodesQueryParameters() {
    let text = "GET /v1/search?q=budget+review&app=Google%20Chrome HTTP/1.1\r\n\r\n"

    guard case .complete(let request) = HTTPRequestParser.parse(Data(text.utf8)) else {
        Issue.record("expected a complete request")
        return
    }
    #expect(request.path == "/v1/search")
    #expect(request.query == ["q": "budget review", "app": "Google Chrome"])
}

@Test(arguments: [
    "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n",
    "GET /?q=a&q=b HTTP/1.1\r\n\r\n",
    "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n",
    "POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n",
    "GET http://evil/ HTTP/1.1\r\n\r\n",
    "GET / SPDY/3\r\n\r\n",
])
func theParserRejectsWhatItDoesNotSupport(text: String) {
    guard case .invalid = HTTPRequestParser.parse(Data(text.utf8)) else {
        Issue.record("expected \(text.debugDescription) to be rejected")
        return
    }
}

@Test func hugeHeadersAreRejectedWithoutWaiting() {
    let text = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 20_000)

    #expect(
        HTTPRequestParser.parse(Data(text.utf8))
            == .invalid(status: 431, reason: "The request headers are too large.")
    )
}

@Test func processesCreatingTheTokenTogetherAllGetTheSavedOne() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-token-race-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let token = ServerToken(dataDirectory: folder)

    let tokens = try await withThrowingTaskGroup(of: String.self) { group in
        for _ in 0..<8 {
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global().async {
                        continuation.resume(with: Result { try token.loadOrCreate() })
                    }
                }
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }

    let saved = try #require(try token.read())
    #expect(tokens == Array(repeating: saved, count: 8))
}

@Test func rotatingTogetherNeverFailsAndLeavesOneOfTheNewTokens() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-token-rotate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let token = ServerToken(dataDirectory: folder)

    let tokens = try await withThrowingTaskGroup(of: String.self) { group in
        for _ in 0..<8 {
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global().async {
                        continuation.resume(with: Result { try token.rotate() })
                    }
                }
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }

    #expect(tokens.contains(try #require(try token.read())))
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        .filter { $0.hasSuffix(".partial") }
    #expect(leftovers.isEmpty)
}

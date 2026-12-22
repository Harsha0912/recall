import Foundation
import Testing

@testable import RecallDrive

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    private var answers: [(Int, String)] = []
    private var sent: [URLRequest] = []

    init(token: String? = nil, answers: [(Int, String)] = []) {
        self.token = token
        self.answers = answers
    }

    var stored: String? { lock.withLock { token } }
    var requests: [URLRequest] { lock.withLock { sent } }
    var clock: Date { lock.withLock { time } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { time.addTimeInterval(seconds) }
    }

    var vault: TokenVault {
        TokenVault(
            read: { self.lock.withLock { self.token } },
            save: { value in self.lock.withLock { self.token = value } },
            remove: { self.lock.withLock { self.token = nil } }
        )
    }

    func answer(_ request: URLRequest) -> (Data, URLResponse) {
        lock.withLock {
            sent.append(request)
            let next = answers.isEmpty ? (500, "") : answers.removeFirst()
            let response =
                HTTPURLResponse(
                    url: request.url ?? URL(fileURLWithPath: "/"),
                    statusCode: next.0,
                    httpVersion: nil,
                    headerFields: nil
                ) ?? URLResponse()
            return (Data(next.1.utf8), response)
        }
    }
}

private struct BoxTransport: DriveTransport {
    let box: Box

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        box.answer(request)
    }

    func upload(for request: URLRequest, fromFile file: URL) async throws
        -> (Data, URLResponse)
    {
        box.answer(request)
    }

    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        let (body, response) = box.answer(request)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-download-\(UUID().uuidString)")
        try body.write(to: file)
        return (file, response)
    }
}

private let client = GoogleClient(id: "id", secret: "secret")

private func session(_ box: Box) -> DriveSession {
    DriveSession(
        client: client,
        vault: box.vault,
        transport: BoxTransport(box: box),
        now: { box.clock }
    )
}

private func tokens(_ access: String, refresh: String? = nil) -> String {
    let extra = refresh.map { #","refresh_token":"\#($0)""# } ?? ""
    return #"{"access_token":"\#(access)","expires_in":3600\#(extra)}"#
}

@Test func signingInKeepsTheRefreshTokenAndReusesTheAccessToken() async throws {
    let box = Box(answers: [(200, tokens("a1", refresh: "r1"))])
    let drive = session(box)
    let signIn = GoogleSignIn(
        client: client,
        redirect: try #require(URL(string: "http://127.0.0.1:5000")),
        state: "s"
    )
    let callback = try #require(URL(string: "http://127.0.0.1:5000/?state=s&code=c"))

    try await drive.finishSignIn(signIn, callback: callback)

    #expect(box.stored == "r1")
    #expect(try await drive.accessToken() == "a1")
    #expect(box.requests.count == 1)
    #expect(try await drive.isSignedIn())
}

@Test func anExpiredAccessTokenIsRefreshedWithTheStoredToken() async throws {
    let box = Box(token: "r1", answers: [(200, tokens("a1")), (200, tokens("a2"))])
    let drive = session(box)

    #expect(try await drive.accessToken() == "a1")
    box.advance(3_600)
    #expect(try await drive.accessToken() == "a2")

    let body = String(decoding: box.requests[1].httpBody ?? Data(), as: UTF8.self)
    #expect(body.contains("refresh_token=r1") && body.contains("grant_type=refresh_token"))
    #expect(box.stored == "r1")
}

@Test func aRevokedRefreshTokenSignsOut() async throws {
    let box = Box(token: "r1", answers: [(400, #"{"error":"invalid_grant"}"#)])
    let drive = session(box)

    await #expect(throws: DriveError.signedOut) { try await drive.accessToken() }
    #expect(box.stored == nil)
}

@Test func otherTokenErrorsKeepTheRefreshToken() async throws {
    let box = Box(token: "r1", answers: [(401, #"{"error":"invalid_client"}"#)])
    let drive = session(box)

    await #expect(throws: DriveError.http(status: 401)) { try await drive.accessToken() }
    #expect(box.stored == "r1")
}

@Test func withoutAStoredTokenNothingIsSent() async throws {
    let box = Box()
    let drive = session(box)

    await #expect(throws: DriveError.signedOut) { try await drive.accessToken() }
    #expect(box.requests.isEmpty)
    #expect(try await drive.isSignedIn() == false)
}

@Test func signingOutForgetsBothTokens() async throws {
    let box = Box(token: "r1", answers: [(200, tokens("a1"))])
    let drive = session(box)
    _ = try await drive.accessToken()

    try await drive.signOut()

    #expect(box.stored == nil)
    await #expect(throws: DriveError.signedOut) { try await drive.accessToken() }
}

@Test func aPinnedTokenStopsWorkingWhenSomeoneSignsOut() async throws {
    let answer = #"{"access_token":"a","expires_in":3600}"#
    let box = Box(token: "refresh", answers: [(200, answer), (200, answer)])
    let session = DriveSession(
        client: GoogleClient(id: "id", secret: "secret"),
        vault: box.vault,
        transport: BoxTransport(box: box),
        now: { box.clock }
    )
    let token = await session.pinnedToken()
    #expect(try await token() == "a")
    try await session.signOut()
    box.vault.saveForTest("another account")
    await #expect(throws: DriveError.accountChanged) { _ = try await token() }
    let next = await session.pinnedToken()
    #expect(try await next() == "a")
}

extension TokenVault {
    fileprivate func saveForTest(_ token: String) { try? save(token) }
}

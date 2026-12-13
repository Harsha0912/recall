import Foundation
import RecallDrive
import Testing
import os

@testable import RecallApp

private struct MemoryCredentials: DriveCredentials {
    private let token = OSAllocatedUnfairLock<String?>(initialState: nil)

    func read() -> String? { token.withLock { $0 } }
    func save(_ value: String) { token.withLock { $0 = value } }
    func remove() { token.withLock { $0 = nil } }
}

struct DriveSessionTests {
    @Test func refreshRotatesTheCredentialAndCachesTheNewAccessToken() async throws {
        let credentials = MemoryCredentials()
        let session = DriveSession(credentials: credentials) { token in
            #expect(token == "original")
            return DriveTokens(
                accessToken: "new",
                refreshToken: "rotated",
                expiresAt: .distantFuture
            )
        }
        try await session.connect(
            DriveTokens(accessToken: "old", refreshToken: "original", expiresAt: .distantPast)
        )
        #expect(try await session.accessToken() == "new")
        #expect(credentials.read() == "rotated")
        #expect(try await session.accessToken() == "new")
    }

    @Test func disconnectClearsBothTokens() async throws {
        let credentials = MemoryCredentials()
        let session = DriveSession(credentials: credentials) { _ in
            Issue.record("Unexpected refresh")
            throw DriveError.signedOut
        }
        try await session.connect(
            DriveTokens(accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture)
        )
        #expect(try await session.accessToken() == "access")
        #expect(try await session.disconnect() == "refresh")
        #expect(credentials.read() == nil)
        await #expect(throws: DriveError.signedOut) { try await session.accessToken() }
    }

    @Test func lateRefreshCannotRestoreADisconnectedAccount() async throws {
        let credentials = MemoryCredentials()
        credentials.save("original")
        let started = AsyncStream<String>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let session = DriveSession(credentials: credentials) { token in
            started.continuation.yield(token)
            for await _ in resume.stream {}
            return DriveTokens(
                accessToken: "late",
                refreshToken: "rotated",
                expiresAt: .distantFuture
            )
        }
        let pending = Task {
            defer { started.continuation.finish() }
            return try await session.accessToken()
        }
        defer { resume.continuation.finish() }
        var requests = started.stream.makeAsyncIterator()
        let request = await requests.next()
        #expect(request == "original")
        #expect(try await session.disconnect() == "original")
        resume.continuation.finish()
        await #expect(throws: DriveError.signedOut) { try await pending.value }
        #expect(credentials.read() == nil)
        await #expect(throws: DriveError.signedOut) { try await session.accessToken() }
    }
}

import AppKit
import Testing

@testable import RecallApp

@MainActor
struct RemoteClipboardTests {
    private let server = FunnelServer("generated.example.ts.net")

    @Test func theAuthorizationItemUsesTheBearerScheme() {
        let item = RemoteAccess.authorizationItem(for: "generated sample with spaces")
        let matches = item?.string(forType: .string) == "Bearer generated sample with spaces"
        #expect(matches)
    }

    private func sample() throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        try #require(item.setData(Data(), forType: .init("test.generated.marker")))
        return item
    }

    @Test func anOwnedCopyBlocksTheURLUntilItClears() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board })
        let server = try #require(server)
        let marker = try sample()
        try #require(clipboard.copyAuthorization(marker))
        let version = board.changeCount
        let types = try #require(board.types)
        #expect(types.contains(.init("org.nspasteboard.ConcealedType")))
        #expect(types.contains(.init("org.nspasteboard.TransientType")))
        clipboard.copyURL(server)
        #expect(board.changeCount == version)
        #expect(clipboard.urlStatus.contains("Paste or save"))
        #expect(clipboard.authorizationStatus.contains("90 seconds"))
        clipboard.clearAuthorization()
        #expect(board.changeCount != version)
        #expect(board.types?.isEmpty != false)
        #expect(clipboard.urlStatus.isEmpty)
        clipboard.copyURL(server)
        #expect(board.string(forType: .string) == server.url)
        #expect(clipboard.urlStatus.contains("URL copied"))
    }

    @Test func eachCopyGetsItsOwnExpiry() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(
            pasteboard: { board },
            authorizationLifetime: .milliseconds(20)
        )
        let first = try sample()
        let second = try sample()
        try #require(clipboard.copyAuthorization(first))
        let prior = board.changeCount
        try #require(clipboard.copyAuthorization(second))
        let current = board.changeCount
        clipboard.expireAuthorization(change: prior)
        #expect(board.changeCount == current)
        #expect(clipboard.authorizationStatus.contains("90 seconds"))
        for _ in 0..<100 where board.changeCount == current {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(board.types?.isEmpty != false)
        #expect(clipboard.authorizationStatus.isEmpty)
        let third = try sample()
        try #require(clipboard.copyAuthorization(third))
        #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        clipboard.clearAuthorization()
    }

    @Test func cleanupDoesNotEraseAReplacementOrANewerURL() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board })
        for copyAgain in [false, true] {
            let marker = try sample()
            try #require(clipboard.copyAuthorization(marker))
            board.clearContents()
            try #require(board.setString("replacement", forType: .string))
            let server = try #require(server)
            if copyAgain { clipboard.copyURL(server) }
            let version = board.changeCount
            clipboard.clearAuthorization()
            #expect(board.changeCount == version)
            #expect(board.string(forType: .string) == (copyAgain ? server.url : "replacement"))
            #expect(clipboard.authorizationStatus.isEmpty)
        }
    }

    @Test func anImmediateReplacementIsNeverClaimedByRecall() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board }) { board, item in
            guard board.writeObjects([item]) else { return false }
            board.clearContents()
            return board.setString("replacement", forType: .string)
        }
        let marker = try sample()
        try #require(clipboard.copyAuthorization(marker))
        #expect(clipboard.authorizationStatus.contains("clipboard changed"))
        clipboard.clearAuthorization()
        #expect(board.string(forType: .string) == "replacement")
        clipboard.copyURL(try #require(server))
        #expect(!clipboard.urlStatus.contains("URL copied"))
        #expect(board.string(forType: .string) == "replacement")
    }

    @Test func failedWritesOfferRecoveryWithoutClaimingOwnership() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board }) { _, _ in false }
        clipboard.copyURL(try #require(server))
        #expect(clipboard.urlStatus.contains("Try Copy URL again"))
        let marker = try sample()
        #expect(!clipboard.copyAuthorization(marker))
        #expect(clipboard.urlStatus.isEmpty)
        #expect(clipboard.authorizationStatus.contains("Try again"))
        let version = board.changeCount
        clipboard.clearAuthorization()
        #expect(board.changeCount == version)
    }

    @Test func copyFeedbackExpiresWithoutClearingTheURLOrNewerWarnings() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(
            pasteboard: { board },
            feedbackLifetime: .milliseconds(10)
        )
        let server = try #require(server)
        clipboard.copyURL(server)
        #expect(clipboard.urlStatus.contains("URL copied"))
        for _ in 0..<100 where !clipboard.urlStatus.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(clipboard.urlStatus.isEmpty)
        #expect(board.string(forType: .string) == server.url)
        clipboard.copyURL(server)
        clipboard.urlUnavailable()
        try await Task.sleep(for: .milliseconds(30))
        #expect(clipboard.urlStatus.contains("unavailable"))
    }

    @Test func returningToSetupRefreshesClipboardOwnership() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board })
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            clipboard: clipboard
        )
        let marker = try sample()
        try #require(clipboard.copyAuthorization(marker))
        clipboard.copyURL(try #require(server))
        #expect(!access.urlStatus.isEmpty)
        let owned = board.changeCount
        access.setupFocused()
        #expect(board.changeCount == owned)
        #expect(!access.copyStatus.isEmpty)
        board.clearContents()
        try #require(board.setString("replacement", forType: .string))
        access.setupFocused()
        #expect(access.urlStatus.isEmpty)
        #expect(access.copyStatus.isEmpty)
        clipboard.clearAuthorization()
        #expect(board.string(forType: .string) == "replacement")
    }
}

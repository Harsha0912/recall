import AppKit
import Testing

@testable import RecallApp

@MainActor
struct RemoteClipboardTests {
    private let server = FunnelServer("generated.example.ts.net")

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
}

import AppKit
import Observation

@MainActor @Observable
final class RemoteClipboard {
    private let pasteboard: () -> NSPasteboard
    private let write: (NSPasteboard, NSPasteboardItem) -> Bool
    private var authorizationChange: Int?
    private(set) var urlStatus = ""
    private(set) var authorizationStatus = ""

    init(
        pasteboard: @escaping () -> NSPasteboard = { .general },
        write: @escaping (NSPasteboard, NSPasteboardItem) -> Bool = { $0.writeObjects([$1]) }
    ) {
        self.pasteboard = pasteboard
        self.write = write
    }

    func copyURL(_ server: FunnelServer) {
        let board = pasteboard()
        refreshOwnership()
        guard authorizationChange == nil else {
            urlStatus =
                "Paste or save the authorization value first. Copy URL will work when the clipboard changes or clears."
            return
        }
        let item = NSPasteboardItem()
        guard item.setString(server.url, forType: .string),
            let change = publish(item, to: board), board.changeCount == change
        else {
            urlStatus = "Couldn’t copy the URL. Try Copy URL again."
            return
        }
        urlStatus = "URL copied. Paste it into the server URL field."
    }

    func copyAuthorization(_ item: NSPasteboardItem) -> Bool {
        resetURLStatus()
        let board = pasteboard()
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
            item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
            let change = publish(item, to: board)
        else {
            authorizationStatus = "Couldn’t copy the authorization value. Try again."
            return false
        }
        authorizationChange = change
        authorizationStatus =
            board.changeCount == change
            ? "Authorization value copied once. Paste within 90 seconds."
            : "The clipboard changed. If you lost the authorization value, stop and pair again."
        return true
    }

    private func publish(_ item: NSPasteboardItem, to board: NSPasteboard) -> Int? {
        let change = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == change, write(board, item) else { return nil }
        return change
    }

    func resetURLStatus() {
        urlStatus = ""
    }

    func refreshOwnership() {
        guard let authorizationChange, pasteboard().changeCount != authorizationChange else {
            return
        }
        self.authorizationChange = nil
        authorizationStatus = ""
        resetURLStatus()
    }

    func urlUnavailable() {
        urlStatus = "The address is unavailable. Check the connection and try again."
    }

    func authorizationUnavailable() {
        authorizationStatus = "Couldn’t verify access. Check the connection and try again."
    }

    func clearAuthorization() {
        authorizationStatus = ""
        guard let authorizationChange else { return }
        let board = pasteboard()
        if board.changeCount == authorizationChange { board.clearContents() }
        self.authorizationChange = nil
        resetURLStatus()
    }
}

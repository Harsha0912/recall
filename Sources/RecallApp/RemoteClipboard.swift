import AppKit
import Observation

@MainActor @Observable
final class RemoteClipboard {
    private let pasteboard: () -> NSPasteboard
    private let write: (NSPasteboard, NSPasteboardItem) -> Bool
    private let feedbackLifetime: Duration
    private let authorizationLifetime: Duration
    @ObservationIgnored private var authorizationExpiry: Task<Void, Never>?
    @ObservationIgnored private var feedbackExpiry: Task<Void, Never>?
    private var authorizationChange: Int?
    private(set) var urlStatus = ""
    private(set) var authorizationStatus = ""

    init(
        pasteboard: @escaping () -> NSPasteboard = { .general },
        feedbackLifetime: Duration = .seconds(6),
        authorizationLifetime: Duration = .seconds(90),
        write: @escaping (NSPasteboard, NSPasteboardItem) -> Bool = { $0.writeObjects([$1]) }
    ) {
        self.pasteboard = pasteboard
        self.feedbackLifetime = feedbackLifetime
        self.authorizationLifetime = authorizationLifetime
        self.write = write
    }

    func copyURL(_ server: FunnelServer) {
        resetURLStatus()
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
        feedbackExpiry = Task { [weak self, feedbackLifetime] in
            try? await Task.sleep(for: feedbackLifetime)
            guard !Task.isCancelled else { return }
            self?.urlStatus = ""
        }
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
        authorizationExpiry?.cancel()
        authorizationChange = change
        authorizationExpiry = Task { [weak self, authorizationLifetime] in
            try? await Task.sleep(for: authorizationLifetime)
            guard !Task.isCancelled else { return }
            self?.expireAuthorization(change: change)
        }
        authorizationStatus =
            board.changeCount == change
            ? "Authorization copied. Paste within 90 seconds."
            : "The clipboard changed. Try Copy Authorization again."
        return true
    }

    private func publish(_ item: NSPasteboardItem, to board: NSPasteboard) -> Int? {
        let change = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == change, write(board, item) else { return nil }
        return change
    }

    func resetURLStatus() {
        feedbackExpiry?.cancel()
        feedbackExpiry = nil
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
        resetURLStatus()
        urlStatus = "The address is unavailable. Check the connection and try again."
    }

    func authorizationUnavailable() {
        authorizationStatus = "Couldn’t verify access. Check the connection and try again."
    }

    func storageUnavailable() {
        authorizationStatus =
            "Can’t access the saved value. Check Keychain and library access, then try again. Existing clients keep working."
    }

    func expireAuthorization(change: Int) {
        guard authorizationChange == change else { return }
        clearAuthorization()
    }

    func clearAuthorization() {
        authorizationExpiry?.cancel()
        authorizationExpiry = nil
        authorizationStatus = ""
        guard let authorizationChange else { return }
        let board = pasteboard()
        if board.changeCount == authorizationChange { board.clearContents() }
        self.authorizationChange = nil
        resetURLStatus()
    }
}

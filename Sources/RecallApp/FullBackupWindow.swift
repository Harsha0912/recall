import AppKit
import SwiftUI

@MainActor
final class FullBackupWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onClose: () -> Void = {}
    private var mayClose: () -> Bool = { true }

    private(set) var timesOpened = 0

    var isOpen: Bool { window != nil }

    func bringForward() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func show<Content: View>(
        title: String,
        mayClose: @escaping () -> Bool,
        onClose: @escaping () -> Void,
        content: (@escaping () -> Void) -> Content
    ) {
        guard window == nil else { return bringForward() }
        self.onClose = onClose
        self.mayClose = mayClose
        let view = content { [weak self] in self?.window?.performClose(nil) }
        let window = Self.makeWindow(title: title, view: view)
        window.delegate = self
        self.window = window
        timesOpened += 1
        window.center()
        bringForward()
    }

    static func makeWindow<Content: View>(title: String, view: Content) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { mayClose() }

    func windowWillClose(_ notification: Notification) {
        window = nil
        let closed = onClose
        onClose = {}
        mayClose = { true }
        closed()
    }
}

@MainActor
final class SecretClipboard {
    static let lifetime: Duration = .seconds(90)
    private let board: NSPasteboard
    private(set) var expiry: Task<Void, Never>?
    private var ownChange: Int?

    init(board: NSPasteboard = .general) { self.board = board }

    func copy(_ secret: String, lifetime: Duration = lifetime) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(secret, forType: .string),
            item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
            item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { return false }
        ownChange = board.changeCount
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: lifetime)
            if !Task.isCancelled { clear() }
        }
        return true
    }

    func clear() {
        guard let ownChange else { return }
        self.ownChange = nil
        if board.changeCount == ownChange { board.clearContents() }
    }
}

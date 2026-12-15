import AppKit
import SwiftUI

@MainActor
final class ContextPreviewController: NSObject, NSWindowDelegate {
    private var window: ContextWindow?
    private(set) var model: ContextPreviewModel?
    private var previous: NSRunningApplication?

    func show() -> ContextPreviewModel {
        let earlier = previous
        dismiss()
        previous = Self.returnTarget(
            front: NSWorkspace.shared.frontmostApplication,
            current: NSRunningApplication.current,
            earlier: earlier
        )
        let model = ContextPreviewModel()
        self.model = model
        let window = ContextWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 560, height: 420)),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.window = window
        window.title = "Recall Context"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.hasShadow = true
        window.level = .floating
        window.sharingType = .none
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.delegate = self
        window.keys = { [weak self] key in self?.handle(key) ?? false }
        window.contentView = NSHostingView(
            rootView: ContextPreviewView(
                model: model,
                copy: { [weak self] in self?.copyNote() },
                cancel: { [weak self] in self?.dismiss(restore: true) }
            )
        )
        if let frame =
            (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main)?.visibleFrame
        {
            let width = min(560, frame.width - 20)
            let height = min(420, frame.height - 20)
            let rect = NSRect(
                x: frame.midX - width / 2,
                y: frame.maxY - height - (frame.height - height) * 0.32,
                width: width,
                height: height
            )
            window.setFrame(rect.integral, display: false)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return model
    }

    nonisolated static func returnTarget<App: Equatable>(
        front: App?,
        current: App,
        earlier: App?
    ) -> App? {
        guard let front, front != current else { return earlier }
        return front
    }

    private func handle(_ code: UInt16) -> Bool {
        switch code {
        case 53, 13: dismiss(restore: true)
        case 36, 76: copyNote()
        default: return false
        }
        return true
    }

    private func copyNote() {
        guard let model, let note = model.copy() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(note, forType: .string)
        Task { [weak self, weak model] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, let model, model === self.model else { return }
            self.dismiss(restore: true)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let current = notification.object as? NSWindow, current === window else { return }
        dismiss()
    }

    func dismiss(restore: Bool = false) {
        model = nil
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        self.window = nil
        if restore, let previous, !previous.isTerminated {
            previous.activate(options: [])
        }
        previous = nil
    }
}

private final class ContextWindow: NSPanel {
    var keys: ((UInt16) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "w": return keys?(13) ?? false
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
            if flags.isEmpty, event.keyCode != 13, keys?(event.keyCode) == true {
                return
            }
        }
        super.sendEvent(event)
    }
}

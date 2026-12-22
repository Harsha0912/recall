import AppKit
import RecallCore
import RecallKit
import SwiftUI

@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    private static var current: OnboardingWindow?

    static func shared(for dataDirectory: URL) -> OnboardingWindow {
        if let current { return current }
        let created = OnboardingWindow(dataDirectory: dataDirectory)
        current = created
        return created
    }

    private let dataDirectory: URL
    private var window: NSWindow?
    private var model: OnboardingModel?
    var onAction: (MenuAction) -> Void = { _ in }
    var searchShortcut: () -> HotKeyCombo? = { nil }
    var latestSeen: @MainActor () async -> String? = { nil }
    var menuBarItemShown: () -> Bool? = { nil }

    init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    @discardableResult
    func showIfNeeded(controller: AppController) -> Bool {
        let record = OnboardingRecord.load(from: dataDirectory)
        guard OnboardingRecord.shouldShow(record: record, report: Permissions.current()) else {
            return false
        }
        controller.pauseIfFirstLaunch(record: record)
        show()
        return true
    }

    func bringForwardIfVisible() -> Bool {
        guard let window, window.isVisible else { return false }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = makeWindow(model: OnboardingModel(menuBarItemShown: menuBarItemShown))
        window.center()
        model?.startPolling()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func makeWindow(model: OnboardingModel) -> NSWindow {
        fit(model, to: NSScreen.main)
        let setup = ClaudeSetup.forThisApp(dataDirectory: dataDirectory)
        let view = OnboardingView(
            model: model,
            claudeCommand: setup?.command,
            runConnect: { reviewed in
                await Task.detached {
                    setup?.connectFromApp(replacing: reviewed) ?? .failed(127)
                }.value
            },
            onSkip: { [weak self] in self?.finish(startRecording: false) },
            onFinish: { [weak self] in self?.finish(startRecording: true) }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to Recall"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        self.model = model
        return window
    }

    private func fit(_ model: OnboardingModel?, to screen: NSScreen?) {
        guard let model, let visible = screen?.visibleFrame else { return }
        let height = Self.contentHeight(in: visible)
        if model.maxHeight != height { model.maxHeight = height }
    }

    static func contentHeight(in visible: NSRect) -> CGFloat {
        NSWindow.contentRect(forFrameRect: visible, styleMask: [.titled, .closable]).height
    }

    func windowDidChangeScreen(_ notification: Notification) {
        fit(model, to: window?.screen)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window, let visible = window.screen?.visibleFrame else { return }
        let origin = Self.origin(for: window.frame, in: visible)
        if origin != window.frame.origin { window.setFrameOrigin(origin) }
    }

    static func origin(for frame: NSRect, in visible: NSRect) -> NSPoint {
        let lowest = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        return NSPoint(x: frame.minX, y: lowest)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model != nil else {
            window = nil
            return true
        }
        finish(startRecording: false)
        return false
    }

    private func finish(startRecording: Bool) {
        guard let model, let window else { return }
<<<<<<< 36de130316ea16ed99af2fcc5484e435a1c357ad
        try? OnboardingRecord(skipped: model.missing).save(in: dataDirectory)
        if startRecording {
            do {
                try RecordingControl(dataDirectory: dataDirectory).update { $0.paused = false }
            } catch {
                DeleteDialogs.showControlProblem(error)
                return
            }
=======
        if startRecording {
            guard model.startRecording(in: dataDirectory) else {
                AccessibilityNotification.Announcement(OnboardingModel.startFailed).post()
                return
            }
        } else {
            try? OnboardingRecord(skipped: model.missing).save(in: dataDirectory)
>>>>>>> 2f074b9705a2cd71d875d30d49b077e0b0045559
        }
        model.stopPolling()
        self.model = nil
        guard startRecording else {
            self.window = nil
            window.close()
            return
        }
        let done = OnboardingDoneView(
            shortcut: searchShortcut()?.symbols,
            latestSeen: latestSeen,
            onAction: { [weak self, weak window] action in
                window?.performClose(nil)
                DispatchQueue.main.async { [weak self] in self?.onAction(action) }
            },
            onDone: { [weak window] in window?.performClose(nil) }
        )
        window.contentViewController = NSHostingController(rootView: done)
        window.center()
    }
}

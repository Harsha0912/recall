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
    func showIfNeeded(controller: AppController, previous: AppStatus?) -> Bool {
        let record = OnboardingRecord.load(from: dataDirectory)
        let report = Permissions.current()
        let returns = PermissionReturn.current(previous: previous, record: record, report: report)
        let moved = PermissionReturn.hasMoved(record: record, report: report)
        noteReleaseIfSettled(record, moved: moved)
        guard returns || moved || OnboardingRecord.shouldShow(record: record, report: report) else {
            return false
        }
        controller.pauseIfFirstLaunch(record: record)
        show(returning: returns, moved: moved)
        return true
    }

    func bringForwardIfVisible() -> Bool {
        guard let window, window.isVisible else { return false }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func show(returning: Bool = false, moved: Bool = false) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let model = OnboardingModel(menuBarItemShown: menuBarItemShown)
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
        window.title = moved ? "Recall" : "Welcome to Recall"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        self.model = model
        model.isReturning = returning
        model.hasMoved = moved
        if returning { window.title = "Recall" }
        model.startPolling()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if returning || moved { window.orderFrontRegardless() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model != nil else {
            window = nil
            return true
        }
        finish(startRecording: false)
        return false
    }

    private func noteReleaseIfSettled(_ record: OnboardingRecord?, moved: Bool) {
        guard let record, record.isRelease != true, !moved, SignedUpdateIdentity.isRelease else {
            return
        }
        save(skipped: record.skipped)
    }

    private func save(skipped: [Permission]) {
        try? OnboardingRecord(
            skipped: skipped,
            isRelease: SignedUpdateIdentity.isRelease ? true : nil
        ).save(in: dataDirectory)
    }

    private func finish(startRecording: Bool) {
        guard let model, let window else { return }
        if !model.hasMoved || model.missing.isEmpty { save(skipped: model.missing) }
        if startRecording {
            do {
                try RecordingControl(dataDirectory: dataDirectory).update { $0.paused = false }
            } catch {
                DeleteDialogs.showControlProblem(error)
                return
            }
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

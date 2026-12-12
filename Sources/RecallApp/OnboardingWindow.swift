import AppKit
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
    var onConnectClaude: () -> Void = {}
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

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let model = OnboardingModel(menuBarItemShown: menuBarItemShown)
        let view = OnboardingView(
            model: model,
            onConnectClaude: { [weak self] in self?.onConnectClaude() },
            onSkip: { [weak self] in self?.finish(startRecording: false) },
            onFinish: { [weak self] in self?.finish(startRecording: true) }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to Recall"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        self.model = model
        model.startPolling()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(startRecording: false)
        return false
    }

    private func finish(startRecording: Bool) {
        guard let model, let window else { return }
        model.stopPolling()
        try? OnboardingRecord(skipped: model.missing).save(in: dataDirectory)
        if startRecording {
            _ = try? RecordingControl(dataDirectory: dataDirectory).update { $0.paused = false }
        }
        self.model = nil
        self.window = nil
        window.close()
    }
}

import AppKit
import RecallKit
import SwiftUI

/// Opens and closes the onboarding window.
///
/// Recording starts at launch either way, so skipping only means that a
/// source without its permission stays off until the switch is turned on.
///
///     OnboardingWindow.shared(for: dataDirectory).showIfNeeded()
@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    /// One window for the app's whole life, so a second call brings the
    /// open window forward instead of opening another.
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

    init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    /// Opens the window on the first launch, or when a permission the user
    /// did not skip is missing. Returns whether it opened.
    @discardableResult
    func showIfNeeded() -> Bool {
        let record = OnboardingRecord.load(from: dataDirectory)
        guard OnboardingRecord.shouldShow(record: record, report: Permissions.current()) else {
            return false
        }
        show()
        return true
    }

    /// Opens the window, or brings it to the front if it is already open.
    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let model = OnboardingModel()
        let view = OnboardingView(
            model: model,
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
        // A menu bar app is never the active app on its own, so without
        // this the window opens behind whatever the user is looking at.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The red close button counts as "Skip for now".
    ///
    /// AppKit calls this for the close button only, not when the app quits.
    /// That matters: Screen Recording makes the user quit and reopen Recall,
    /// and the window must come back afterwards for the remaining steps.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(startRecording: false)
        return false
    }

    /// Remembers the permissions still missing, so the window only comes back
    /// for a new one, then closes the window.
    private func finish(startRecording: Bool) {
        guard let model, let window else { return }
        model.stopPolling()
        try? OnboardingRecord(skipped: model.missing).save(in: dataDirectory)
        if startRecording {
            // A no-op on first launch. If the user had paused, the button
            // says "Start recording", so it resumes.
            _ = try? RecordingControl(dataDirectory: dataDirectory).update { $0.paused = false }
        }
        self.model = nil
        self.window = nil
        window.close()
    }
}

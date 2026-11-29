import AppKit
import OSLog
import RecallCore
import RecallKit
import RecallScreen

/// Owns the menu bar icon, its menu, and the capture timer.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The pane in System Settings where the Accessibility switch lives.
    private static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )

    /// Writes to the system log. Read it with
    /// `log show --last 5m --predicate 'subsystem == "io.github.harsha0912.recall"'`.
    private let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "capture")

    private let dataDirectory = DataDirectory.resolve()
    private lazy var worker = CaptureWorker(dataDirectory: dataDirectory)

    /// Kept as a property because macOS removes the icon once nothing holds it.
    private var statusItem: NSStatusItem?
    private let stateItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let countItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private lazy var retryItem = NSMenuItem(
        title: "Retry",
        action: #selector(retry),
        keyEquivalent: ""
    )
    private var timer: Timer?
    /// True while a capture runs, so a slow capture never stacks up behind another.
    private var isCapturing = false
    /// The last status written to `app-status.json`, to skip identical writes.
    private var lastStatus: AppStatus?
    private var lastCaptureAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "clock.arrow.circlepath",
            accessibilityDescription: "Recall"
        )
        item.menu = makeMenu()
        statusItem = item

        // Without the permission, ask once at launch. macOS shows its own
        // dialog and adds Recall to the Accessibility list, so the user only
        // has to flip the switch.
        let trusted = AccessibilityReader.isTrusted
        if !trusted {
            AccessibilityReader.requestPermission()
        }
        let folder = dataDirectory.path
        logger.log("launched, data folder \(folder, privacy: .public), trusted \(trusted)")
        writeStatus(.starting)
        start()
    }

    /// Opens the database once, then starts the timer.
    ///
    /// If opening fails we stop and wait for Retry. Trying again on every
    /// tick could show a Keychain password prompt every two seconds.
    private func start() {
        Task {
            do {
                let opened = try await worker.open()
                countItem.title = "\(opened.momentCount) moments saved"
                logger.log("opened database, \(opened.momentCount, privacy: .public) moments")
                startTimer(interval: opened.captureInterval)
                tick()
            } catch {
                stateItem.title = "Could not open: \(error)"
                retryItem.isHidden = false
                writeStatus(.error, message: "\(error)")
                logger.error("open failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Scheduled in the common run loop modes, so the timer keeps firing
    /// while the menu is open. The default mode pauses during menu tracking.
    private func startTimer(interval: TimeInterval) {
        timer?.invalidate()
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    /// One capture. Runs on every timer tick. The state line is set from the
    /// result only, so it never flips to "Recording" and back to an error.
    private func tick() {
        guard AccessibilityReader.isTrusted else {
            stateItem.title = "Needs Accessibility permission"
            writeStatus(.needsPermission)
            return
        }
        guard !isCapturing else { return }

        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                let report = try await worker.captureOnce()
                stateItem.title = "Recording"
                lastCaptureAt = Date()
                writeStatus(.recording)
                countItem.title = "\(report.momentCount) moments saved"
                let kind = report.outcome.kind
                let total = report.momentCount
                logger.log("capture: \(kind, privacy: .public), total \(total, privacy: .public)")
            } catch {
                stateItem.title = "Error: \(error)"
                writeStatus(.error, message: "\(error)")
                logger.error("capture failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Tells `recall status` what the app is doing. Writes when something
    /// changed, and otherwise at most every `AppStatus.heartbeat` seconds.
    private func writeStatus(_ state: AppStatus.State, message: String? = nil) {
        let now = Date()
        let status = AppStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            version: RecallVersion.current,
            accessibilityTrusted: AccessibilityReader.isTrusted,
            state: state,
            message: message,
            lastCaptureAt: lastCaptureAt,
            writtenAt: now
        )
        if let last = lastStatus,
            last.state == status.state,
            last.message == status.message,
            last.accessibilityTrusted == status.accessibilityTrusted,
            now.timeIntervalSince(last.writtenAt) < AppStatus.heartbeat
        {
            return
        }
        do {
            try AppStatusFile.write(status, in: dataDirectory)
            lastStatus = status
        } catch {
            logger.error("status write failed: \(String(describing: error), privacy: .public)")
        }
    }

    @objc private func retry() {
        retryItem.isHidden = true
        stateItem.title = "Starting…"
        start()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let title = NSMenuItem(
            title: "Recall \(RecallVersion.current)",
            action: nil,
            keyEquivalent: ""
        )
        title.isEnabled = false
        menu.addItem(title)
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        countItem.isEnabled = false
        menu.addItem(countItem)
        retryItem.target = self
        retryItem.isHidden = true
        menu.addItem(retryItem)

        menu.addItem(.separator())

        let settings = NSMenuItem(
            title: "Open Accessibility Settings…",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Recall",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        return menu
    }

    @objc private func openAccessibilitySettings() {
        guard let url = Self.accessibilitySettingsURL else { return }
        NSWorkspace.shared.open(url)
    }
}

extension CaptureOutcome {
    /// A short label for the log that never includes captured text.
    fileprivate var kind: String {
        switch self {
        case .saved: "saved"
        case .updated: "updated"
        case .excluded: "excluded"
        case .unchanged: "unchanged"
        case .nothingOnScreen: "nothing on screen"
        }
    }
}

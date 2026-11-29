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

    private let config = RecallConfig(dataDirectory: DataDirectory.resolve())
    private lazy var worker = CaptureWorker(config: config)

    /// Kept as a property because macOS removes the icon once nothing holds it.
    private var statusItem: NSStatusItem?
    private let stateItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let countItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var timer: Timer?
    /// True while a capture runs, so a slow capture never stacks up behind another.
    private var isCapturing = false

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
        let folder = config.dataDirectory.path
        logger.log("launched, data folder \(folder, privacy: .public), trusted \(trusted)")

        showMomentCount()
        timer = Timer.scheduledTimer(withTimeInterval: config.captureInterval, repeats: true) {
            [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    /// One capture. Runs on every timer tick.
    private func tick() {
        let trusted = AccessibilityReader.isTrusted
        stateItem.title = trusted ? "Recording" : "Needs Accessibility permission"
        guard trusted, !isCapturing else { return }

        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                let report = try await worker.captureOnce()
                countItem.title = "\(report.momentCount) moments saved"
                let kind = report.outcome.kind
                let total = report.momentCount
                logger.log("capture: \(kind, privacy: .public), total \(total, privacy: .public)")
            } catch {
                stateItem.title = "Error: \(error)"
                logger.error("capture failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Fills in the count at launch, before the first capture, so the menu
    /// shows it even while the app still waits for the permission.
    private func showMomentCount() {
        Task {
            do {
                let count = try await worker.momentCount()
                countItem.title = "\(count) moments saved"
                logger.log("opened database, \(count, privacy: .public) moments")
            } catch {
                stateItem.title = "Error: \(error)"
                logger.error("open failed: \(String(describing: error), privacy: .public)")
            }
        }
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
        case .excluded: "excluded"
        case .unchanged: "unchanged"
        case .nothingOnScreen: "nothing on screen"
        }
    }
}

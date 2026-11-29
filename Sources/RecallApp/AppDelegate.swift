import AppKit
import OSLog
import RecallCore
import RecallKit
import RecallScreen
import RecallServer
import RecallStorage

/// Starts the capture sources at launch, stops them at quit, and keeps the
/// menu and `app-status.json` up to date.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Writes to the system log. Read it with
    /// `log show --last 5m --predicate 'subsystem == "io.github.harsha0912.recall"'`.
    private let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "capture")

    private let dataDirectory = DataDirectory.resolve()
    private lazy var control = RecordingControl(dataDirectory: dataDirectory)
    private lazy var statusWriter = AppStatusWriter(dataDirectory: dataDirectory, logger: logger)
    private lazy var menu = StatusMenu(
        onRetry: { [weak self] in self?.start() },
        onRequestPermissions: { [weak self] in self?.requestPermissions() }
    )

    /// Kept as a property because macOS removes the icon once nothing holds it.
    private var statusItem: NSStatusItem?
    private var sources: LiveSources?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "clock.arrow.circlepath",
            accessibilityDescription: "Recall"
        )
        item.menu = menu.menu
        statusItem = item

        // Install and start at login: on first launch, or when a permission
        // went missing, the onboarding window walks through all three. When
        // it stays closed and Accessibility is missing, ask once: macOS shows
        // its own dialog and adds Recall to the Accessibility list.
        let trusted = AccessibilityReader.isTrusted
        let onboardingOpened = OnboardingWindow.shared(for: dataDirectory).showIfNeeded()
        if !trusted && !onboardingOpened {
            AccessibilityReader.requestPermission()
        }
        let folder = dataDirectory.path
        logger.log("launched, data folder \(folder, privacy: .public), trusted \(trusted)")
        statusWriter.write(.starting)
        start()
    }

    /// Stops every source before quitting, so files in progress are finished.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let sources else { return .terminateNow }
        Task {
            await sources.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Opens the database once, then starts every source.
    ///
    /// If opening fails we stop and wait for Retry. Trying again on every
    /// tick could show a Keychain password prompt every two seconds.
    private func start() {
        let directory = dataDirectory
        Task {
            do {
                // Opening reads the Keychain, so keep it off the main thread.
                let context = try await Task.detached {
                    try CaptureContext.live(config: ConfigFile.load(dataDirectory: directory))
                }.value
                let live = try makeSources(context: context)
                sources = live
                await live.start(control: control)
                logger.log("started \(live.sources.count, privacy: .public) sources")
            } catch {
                menu.showOpenFailure("\(error)")
                statusWriter.write(.error, message: "\(error)")
                logger.error("open failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Every source the app runs. Later work fills in the placeholders in
    /// their own modules; this list stays the same.
    private func makeSources(context: CaptureContext) throws -> LiveSources {
        let pipeline = try CapturePipeline.live(
            config: context.config,
            store: context.database.moments
        )
        let screenText = ScreenTextSource(
            pipeline: pipeline,
            interval: context.config.captureInterval,
            onReport: { [weak self] report in
                Task { @MainActor in self?.handle(report) }
            }
        )
        let list =
            LiveSources.standard(context: context, screenText: screenText)
            + [LocalServer(context: context, control: control)]
        return LiveSources(sources: list)
    }

    /// Shows one screen text tick in the menu, the status file and the log.
    /// The log line never includes captured text.
    private func handle(_ report: ScreenTextSource.Report) {
        menu.show(report)
        let state: AppStatus.State
        var message: String?
        switch report {
        case .captured(let outcome, let total):
            state = .recording
            statusWriter.captured(at: Date())
            logger.log(
                "capture: \(outcome.kind, privacy: .public), total \(total, privacy: .public)"
            )
        case .paused:
            state = .paused
        case .needsPermission:
            state = .needsPermission
        case .failed(let failure):
            state = .error
            message = failure
            logger.error("capture failed: \(failure, privacy: .public)")
        }
        Task {
            if let sources {
                statusWriter.sourceLines = await sources.statusLines()
            }
            statusWriter.write(state, message: message)
        }
    }

    private func requestPermissions() {
        Task {
            let stillMissing = await PermissionRequester.requestMissing()
            logger.log("still missing: \(stillMissing.map(\.rawValue), privacy: .public)")
        }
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

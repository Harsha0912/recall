import AppKit
import OSLog
import RecallCore
import RecallKit
import RecallScreen
import RecallServer
import RecallStorage

/// Starts the capture sources at launch, stops them at quit, and connects
/// the pieces: `AppController` holds the state, `StatusItemController`
/// draws it, and `AppStatusWriter` reports it to `recall status`.
///
/// Menu actions are in `AppDelegate+Actions.swift`, and sleep, wake and the
/// lock screen in `AppDelegate+Session.swift`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Writes to the system log. Read it with
    /// `log show --last 5m --predicate 'subsystem == "io.github.harsha0912.recall"'`.
    let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "capture")

    let dataDirectory = DataDirectory.resolve()
    lazy var controller = AppController(control: RecordingControl(dataDirectory: dataDirectory))
    lazy var statusWriter = AppStatusWriter(dataDirectory: dataDirectory, logger: logger)
    lazy var statusItem = StatusItemController { [weak self] action in self?.handle(action) }
    let awayGate = AwayGate()
    let hotKeys = GlobalHotKeys()
    var context: CaptureContext?
    var sources: LiveSources?
    /// Start and stop calls queue up here, so a quick sleep and wake can
    /// never run "start" before "stop" has finished.
    var lifecycle: Task<Void, Never>?
    var retention = RetentionSchedule()
    var isRetentionRunning = false
    private var controlObservation: RecordingObservation?
    private var sessionWatcher: SessionWatcher?
    private var housekeeping: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.onChange = { [weak self] state in self?.stateChanged(state) }
        statusItem.show(controller.state)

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
        statusWriter.write(controller.state)
        showOnboardingIfNeeded()
        watchControlFile()
        sessionWatcher = makeSessionWatcher()
        startHousekeeping()
        start()
    }

    /// The install work adds its onboarding window call here, and only here.
    private func showOnboardingIfNeeded() {}

    /// Stops every source before quitting, so files in progress are finished.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        housekeeping?.invalidate()
        sessionWatcher?.stop()
        controlObservation?.cancel()
        guard sources != nil else { return .terminateNow }
        queueLifecycle { await $0.stop() }
        let last = lifecycle
        Task {
            await last?.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Opens the database once, then starts every source.
    ///
    /// If opening fails we stop and wait for Retry. Trying again on every
    /// tick could show a Keychain password prompt every two seconds.
    func start() {
        let directory = dataDirectory
        Task {
            do {
                let config = try ConfigFile.load(dataDirectory: directory)
                registerHotKeys(config.hotKeys)
                // Opening reads the Keychain, so keep it off the main thread.
                let context = try await Task.detached { try CaptureContext.live(config: config) }
                    .value
                let live = try makeSources(context: context)
                self.context = context
                sources = live
                controller.update { $0.isDatabaseOpen = true }
                queueLifecycle { [control = controller.control] in await $0.start(control: control)
                }
                logger.log("started \(live.sources.count, privacy: .public) sources")
                runRetentionIfDue()
            } catch {
                controller.update { $0.openFailure = "\(error)" }
                logger.error("open failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Every source the app runs. The recorders are wrapped so they also
    /// pause while the screen is locked; the local server keeps running.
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
        let recorders = LiveSources.standard(context: context, screenText: screenText).map {
            AwayAwareSource(wrapping: $0, gate: awayGate) as any CaptureSource
        }
        // The server and the indexer record nothing, so they keep running
        // while the screen is locked.
        let unwrapped: [any CaptureSource] = [
            LocalServer(context: context, control: controller.control),
            EmbeddingIndexer.live(context: context),
        ]
        return LiveSources(sources: recorders + unwrapped)
    }

    /// Runs `work` on the sources after every start or stop queued before it.
    func queueLifecycle(_ work: @escaping @Sendable (LiveSources) async -> Void) {
        guard let sources else { return }
        let previous = lifecycle
        lifecycle = Task {
            await previous?.value
            await work(sources)
        }
    }

    /// Shows one screen text tick in the menu, the status file and the log.
    /// The log line never includes captured text.
    private func handle(_ report: ScreenTextSource.Report) {
        if case .failed(let failure) = report {
            logger.error("capture failed: \(failure, privacy: .public)")
        }
        if case .captured(let outcome, let total) = report {
            statusWriter.captured(at: Date())
            logger.log(
                "capture: \(outcome.logLabel, privacy: .public), total \(total, privacy: .public)"
            )
        }
        controller.show(report)
        refreshSourceLines()
    }

    /// Asks every source for its status line, for the menu and `recall status`.
    func refreshSourceLines() {
        guard let sources else { return }
        Task {
            let lines = await sources.statusLines()
            if lines != controller.state.sourceLines {
                controller.update { $0.sourceLines = lines }
            }
        }
    }

    private func stateChanged(_ state: MenuState) {
        statusItem.show(state)
        statusWriter.write(state)
    }

    /// Follows `control.json`, so `recall pause` in a terminal changes the
    /// icon and `app-status.json` within about half a second.
    private func watchControlFile() {
        controlObservation = controller.control.observe { [weak self] state in
            Task { @MainActor in
                self?.logger.log(
                    "control.json changed: paused \(state.paused), call mode \(state.callMode)"
                )
                self?.controller.controlChanged(state)
                self?.refreshSourceLines()
            }
        }
    }

    /// Every 5 seconds: end a timed pause that has run its time, and run the
    /// retention job when it is due. Both compare clock times, so a timer
    /// that was asleep for hours fires once on wake, not in a burst.
    private func startHousekeeping() {
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.doHousekeeping() }
        }
        RunLoop.main.add(timer, forMode: .common)
        housekeeping = timer
    }
}

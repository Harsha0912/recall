import AppKit
import OSLog
import RecallCore
import RecallKit
import RecallScreen
import RecallServer
import RecallStorage

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "capture")

    let dataDirectory = DataDirectory.resolve()
    lazy var controller = AppController(control: RecordingControl(dataDirectory: dataDirectory))
    lazy var statusWriter = AppStatusWriter(dataDirectory: dataDirectory, logger: logger)
    lazy var statusItem = StatusItemController { [weak self] action in self?.handle(action) }
    let awayGate = AwayGate()
    let hotKeys = GlobalHotKeys()
    var context: CaptureContext?
    var sources: LiveSources?
    var lifecycle: Task<Void, Never>?
    var retention = RetentionSchedule()
    var databaseWatch: DatabaseFileWatch?
    var isRetentionRunning = false
    private var controlObservation: RecordingObservation?
    private var sessionWatcher: SessionWatcher?
    private var housekeeping: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.onChange = { [weak self] state in self?.stateChanged(state) }
        statusItem.show(controller.state)

        let folder = dataDirectory.path
        let trusted = AccessibilityReader.isTrusted
        logger.log("launched, data folder \(folder, privacy: .public), trusted \(trusted)")
        statusWriter.write(controller.state)
        showOnboardingIfNeeded()
        watchControlFile()
        sessionWatcher = makeSessionWatcher()
        startHousekeeping()
        start()
    }

    private func showOnboardingIfNeeded() {
        let window = OnboardingWindow.shared(for: dataDirectory)
        window.onConnectClaude = { [weak self] in self?.showClaudeSetup() }
        let opened = window.showIfNeeded(controller: controller)
        if !opened && !AccessibilityReader.isTrusted {
            AccessibilityReader.requestPermission()
        }
    }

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

    func start() {
        let directory = dataDirectory
        Task {
            do {
                let config = try ConfigFile.load(dataDirectory: directory)
                registerHotKeys(config.hotKeys)
                controller.update { $0.isServerEnabled = config.server.isEnabled }
                let upgrade = DatabaseUpgrade(progress: { [weak self] step in
                    Task { @MainActor in self?.controller.update { $0.upgrade = step } }
                })
                var context = try await Task.detached {
                    try CaptureContext.live(config: config, upgrade: upgrade)
                }
                .value
                context.config.server.enabled = controller.state.isServerEnabled
                let live = try makeSources(context: context)
                self.context = context
                sources = live
                databaseWatch = DatabaseFileWatch(dataDirectory: directory)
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

    func queueLifecycle(_ work: @escaping @Sendable (LiveSources) async -> Void) {
        guard let sources else { return }
        let previous = lifecycle
        lifecycle = Task {
            await previous?.value
            await work(sources)
        }
    }

    func handle(_ report: ScreenTextSource.Report) {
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

    private func startHousekeeping() {
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.doHousekeeping() }
        }
        RunLoop.main.add(timer, forMode: .common)
        housekeeping = timer
    }
}

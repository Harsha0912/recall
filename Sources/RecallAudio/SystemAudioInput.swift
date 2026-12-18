import AppKit
import Foundation
import RecallCore

final class SystemAudioInput: AudioInput, @unchecked Sendable {
    let lock = NSLock()
    let source: any SystemAudioSource
    let silencedApps: SilencedApps
    let runningApps: @Sendable () -> [ListedApp]
    let now: @Sendable () -> ContinuousClock.Instant
    let refreshInterval: Duration?
    let windowEvents: (any WindowEventWatch)?
    let deadline: SurveyDeadline
    let outputWatch: (any AudioOutputWatch)?
    let ledger: AudioHoldLedger
    let reportsSurveyCounts: Bool
    private var surveyCounts: AudioSurveyCounts?
    var silencedBy = AudioDrop.silenced
    var history = OutputHistory()
    var guards: [PlaybackSilence] = []
    var formerGuards: [PlaybackSilence: ContinuousClock.Instant] = [:]
    var silencedForPlayback = false
    var forcedMute = false
    var windowEventTimes: [ContinuousClock.Instant] = []
    var onSamples: (@Sendable (AudioSamples) -> Void)?
    var filter: SystemAudioFilter?
    var appliedFilter: SystemAudioFilter?
    var lastAudibleFilter = SystemAudioFilter.hearingNothing
    var filterTask: Task<Void, Never>?
    var sourceStarted = false
    private var requestedAt: ContinuousClock.Instant?
    var held = HeldSystemAudio()
    var session = 0
    var surveying = false
    var surveyAgain = false
    var refreshTask: Task<Void, Never>?
    var launchObserver: NSObjectProtocol?
    var note: String?
    var noteDetails: [String] = []
    var loggedSurvey: String?
    let logSurvey: @Sendable (String) -> Void
    let ownApp: ListedApp?
    let previews: PreviewAudioGate
    var selfExcludedSince: ContinuousClock.Instant? {
        didSet { previews.systemLeavesOutRecall(from: selfExcludedSince) }
    }

    init(
        silencedApps: @escaping SilencedApps,
        source: any SystemAudioSource = ScreenCaptureAudioSource(),
        windowEvents: (any WindowEventWatch)? = nil,
        runningApps: @escaping @Sendable () -> [ListedApp] = {
            NSWorkspace.shared.runningApplications.compactMap { app in
                app.bundleIdentifier.map {
                    ListedApp(processID: app.processIdentifier, bundleID: $0)
                }
            }
        },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        refreshInterval: Duration? = .seconds(2),
        deadline: SurveyDeadline = SurveyDeadline(),
        outputWatch: (any AudioOutputWatch)? = nil,
        ledger: AudioHoldLedger = AudioHoldLedger(),
        reportsSurveyCounts: Bool = false,
        logSurvey: @escaping @Sendable (String) -> Void = {
            AudioLog.logger.log("\($0, privacy: .public)")
        },
        ownApp: ListedApp? = .playerHost,
        previews: PreviewAudioGate = .shared
    ) {
        self.logSurvey = logSurvey
        self.ownApp = ownApp
        self.previews = previews
        self.silencedApps = silencedApps
        self.source = source
        self.runningApps = runningApps
        self.now = now
        self.refreshInterval = refreshInterval
        self.windowEvents = windowEvents
        self.deadline = deadline
        self.outputWatch = outputWatch
        self.ledger = ledger
        self.reportsSurveyCounts = reportsSurveyCounts
    }

    func countSurvey(session current: Int, _ update: (inout AudioSurveyCounts) -> Void) {
        guard reportsSurveyCounts else { return }
        lock.withLock {
            guard session == current, var counts = surveyCounts else { return }
            update(&counts)
            surveyCounts = counts
        }
    }

    func statusNote() -> String? {
        lock.withLock { note }
    }

    func statusDetails() -> [String] {
        lock.withLock {
            let tally = ledger.snapshot
            guard filter != nil || tally.received > 0 else { return noteDetails }
            let waiting = held.heldSeconds
            let hold = tally.summary(held: waiting, silenced: ledger.silencedSeconds)
            let surveys = ledger.surveys.snapshot.summary.map { ["system audio surveys: " + $0] }
            var details = noteDetails
            if !formerGuards.isEmpty {
                details.append(
                    "Recent window privacy check. Some system audio may still be omitted."
                )
            }
            details += ["system audio hold: " + hold] + (surveys ?? [])
            if filter != nil, let surveyCounts { details.append(surveyCounts.line) }
            if reportsSurveyCounts, filter != nil {
                details.append(tally.sampleBalance(held: waiting))
            }
            if let requestedAt, let delivery = source.delivery, delivery.session == session {
                details.append(delivery.line(requestedAt: requestedAt, now: now()))
            }
            return details
        }
    }

    func savingNothing() -> String? {
        lock.withLock { filter == nil ? nil : ledger.savingNothing() }
    }

    func permission() -> AudioPermission {
        source.permission()
    }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let requested = source.delivery.map { _ in now() }
        let current = await resetSession()
        guard lock.withLock({ session == current }) else { throw CancellationError() }
        startWatchingOutput(session: current)
        let surveyedAt = now()
        let filter: SystemAudioFilter
        let note: SurveyNote
        switch await surveyedFilter(surveyedAt: surveyedAt, session: current) {
        case .success(let found): (filter, note) = found
        case .failure(let error):
            if lock.withLock({ session == current }) { outputWatch?.stop() }
            throw error
        }
        let effective = try lock.withLock {
            guard current == session else { throw CancellationError() }
            self.note = note.text
            noteDetails = note.details
            formerGuards = [:]
            replaceGuards(with: note.guards, at: surveyedAt)
            forcedMute = note.forcedMute
            silencedForPlayback = note.forPlayback
            silencedBy = note.forPlayback ? .surveyLoud : .silenced
            ledger.restart()
            requestedAt = requested
            self.onSamples = onSamples
            self.filter = filter
            held = HeldSystemAudio(keptFrom: surveyedAt)
            windowEventTimes = []
            silenceIfUnsafe()
            markSilence()
            return self.filter ?? filter
        }
        remember(note, session: current)
        do {
            try await source.start(
                session: current,
                filter: effective,
                onSamples: { [weak self] in self?.received($0, session: current) },
                onStop: { [weak self] reason in
                    guard let self else { return }
                    let stillRunning = self.lock.withLock {
                        self.session == current && self.filter != nil
                    }
                    guard stillRunning else { return }
                    onStop(reason)
                }
            )
        } catch {
            let active = lock.withLock {
                guard session == current else { return false }
                self.onSamples = nil
                self.filter = nil
                markSilence()
                return true
            }
            if active { outputWatch?.stop() }
            throw error
        }
        let ownLeftOut = leavesOutOwnApp(session: current)
        let active = lock.withLock {
            guard session == current else { return false }
            sourceStarted = true
            appliedFilter = effective
            lastAudibleFilter = effective
            selfExcludedSince = ownLeftOut ? surveyedAt : nil
            _ = scheduleFilterUpdate()
            return true
        }
        guard active else { return }
        Self.log(effective)
        windowEvents?.start { [weak self] in self?.windowChanged(session: current) }
        startRefreshing(session: current)
    }

    func stop() async {
        _ = await resetSession()
    }

    private func resetSession() async -> Int {
        let (current, refresh, observer, update) = lock.withLock {
            session += 1
            if reportsSurveyCounts { surveyCounts = AudioSurveyCounts() }
            defer {
                onSamples = nil
                filter = nil
                appliedFilter = nil
                selfExcludedSince = nil
                sourceStarted = false
                filterTask = nil
                surveying = false
                surveyAgain = false
                markSilence()
                ledger.dropped(.stopped, held.dropAll())
                refreshTask = nil
                launchObserver = nil
                guards = []
                formerGuards = [:]
                forcedMute = false
                silencedForPlayback = false
            }
            return (session, refreshTask, launchObserver, filterTask)
        }
        update?.cancel()
        refresh?.cancel()
        windowEvents?.stop()
        outputWatch?.stop()
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        await source.stop(session: current)
        return current
    }

    func discardHeld() {
        lock.withLock { ledger.dropped(.away, held.dropAll()) }
    }

    var heldSeconds: TimeInterval {
        lock.withLock { held.heldSeconds }
    }

    private func windowChanged(session current: Int) {
        let surveys = lock.withLock {
            guard current == session else { return false }
            windowEventTimes.append(now())
            return refreshInterval != nil
        }
        if surveys {
            Task { await refreshFilter(session: current) }
        }
    }

    private func received(_ piece: AudioSamples, session current: Int) {
        lock.withLock {
            guard current == session, let filter else { return }
            ledger.received(piece.seconds)
            guard filter != .hearingNothing else {
                ledger.dropped(silencedBy, piece.seconds)
                return
            }
            guard filterTask == nil, appliedFilter == filter else {
                ledger.dropped(.settling, piece.seconds)
                return
            }
            var piece = piece
            piece.leavesOutRecall = selfExcludedSince.map { piece.heardAt >= $0 } ?? false
            ledger.dropped(held.hold(piece))
        }
    }

    func leavesOutOwnApp(session current: Int) -> Bool {
        guard let ownApp else { return false }
        return source.leavesOut(ownApp, session: current)
    }
}

extension ListedApp {
    static var playerHost: ListedApp? {
        let app = NSRunningApplication.current
        return playerHost(
            processID: app.processIdentifier,
            bundleID: app.bundleIdentifier,
            policy: app.activationPolicy,
            executable: app.executableURL,
            bundleExecutable: Bundle.main.executableURL
        )
    }

    static func playerHost(
        processID: Int32,
        bundleID: String?,
        policy: NSApplication.ActivationPolicy,
        executable: URL?,
        bundleExecutable: URL?
    ) -> ListedApp? {
        guard policy != .prohibited, let bundleID, let executable, let bundleExecutable,
            executable.resolvingSymlinksInPath().standardizedFileURL
                == bundleExecutable.resolvingSymlinksInPath().standardizedFileURL
        else { return nil }
        return ListedApp(processID: processID, bundleID: bundleID)
    }
}

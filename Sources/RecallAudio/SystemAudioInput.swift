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
    var silencedBy = AudioDrop.silenced
    var history = OutputHistory()
    var guards: [PlaybackSilence] = []
    var formerGuards: [PlaybackSilence: ContinuousClock.Instant] = [:]
    var silencedForPlayback = false
    var windowEventTimes: [ContinuousClock.Instant] = []
    var onSamples: (@Sendable (AudioSamples) -> Void)?
    var filter: SystemAudioFilter?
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
        logSurvey: @escaping @Sendable (String) -> Void = {
            AudioLog.logger.log("\($0, privacy: .public)")
        }
    ) {
        self.logSurvey = logSurvey
        self.silencedApps = silencedApps
        self.source = source
        self.runningApps = runningApps
        self.now = now
        self.refreshInterval = refreshInterval
        self.windowEvents = windowEvents
        self.deadline = deadline
        self.outputWatch = outputWatch
        self.ledger = ledger
    }

    func statusNote() -> String? {
        lock.withLock { note }
    }

    func statusDetails() -> [String] {
        lock.withLock {
            guard filter != nil || ledger.snapshot.received > 0 else { return noteDetails }
            let hold = ledger.snapshot.summary(
                held: held.heldSeconds,
                silenced: ledger.silencedSeconds
            )
            let surveys = ledger.surveys.snapshot.summary.map { ["system audio surveys: " + $0] }
            var details = noteDetails
            if !formerGuards.isEmpty {
                details.append(
                    "Recent window privacy check. Some system audio may still be omitted."
                )
            }
            return details + ["system audio hold: " + hold] + (surveys ?? [])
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
        await stop()
        startWatchingOutput()
        let surveyedAt = now()
        let filter: SystemAudioFilter
        let note: SurveyNote
        switch await surveyedFilter(surveyedAt: surveyedAt) {
        case .success(let found): (filter, note) = found
        case .failure(let error):
            outputWatch?.stop()
            throw error
        }
        let (current, effective) = lock.withLock {
            session += 1
            self.note = note.text
            noteDetails = note.details
            formerGuards = [:]
            replaceGuards(with: note.guards, at: surveyedAt)
            silencedForPlayback = note.forPlayback
            silencedBy = note.forPlayback ? .surveyLoud : .silenced
            ledger.restart()
            self.onSamples = onSamples
            self.filter = filter
            held = HeldSystemAudio(keptFrom: surveyedAt)
            windowEventTimes = []
            _ = silenceIfUnsafe()
            markSilence()
            return (session, self.filter ?? filter)
        }
        remember(note)
        do {
            try await source.start(
                filter: effective,
                onSamples: { [weak self] in self?.received($0, session: current) },
                onStop: onStop
            )
        } catch {
            lock.withLock {
                self.onSamples = nil
                self.filter = nil
                markSilence()
            }
            outputWatch?.stop()
            throw error
        }
        Self.log(effective)
        windowEvents?.start { [weak self] in self?.windowChanged(session: current) }
        startRefreshing()
    }

    func stop() async {
        let (refresh, observer) = lock.withLock {
            defer {
                session += 1
                onSamples = nil
                filter = nil
                markSilence()
                ledger.dropped(.stopped, held.dropAll())
                refreshTask = nil
                launchObserver = nil
                guards = []
                formerGuards = [:]
                silencedForPlayback = false
            }
            return (refreshTask, launchObserver)
        }
        refresh?.cancel()
        windowEvents?.stop()
        outputWatch?.stop()
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        await source.stop()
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
            Task { await refreshFilter() }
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
            ledger.dropped(held.hold(piece))
        }
    }
}

import AppKit
import Foundation

extension SystemAudioInput {
    func startRefreshing() {
        guard let refreshInterval else { return }
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: refreshInterval)
                guard !Task.isCancelled else { return }
                await self?.refreshFilter()
            }
        }
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.refreshFilter() }
        }
        lock.withLock {
            refreshTask = task
            launchObserver = observer
        }
    }

    func refreshFilter() async {
        let first = lock.withLock {
            guard !surveying else {
                surveyAgain = true
                return false
            }
            surveying = true
            return true
        }
        guard first else { return }
        var again = true
        while again {
            await surveyOnce()
            again = lock.withLock {
                let more = surveyAgain
                surveyAgain = false
                surveying = more
                return more
            }
        }
    }

    private func surveyOnce() async {
        let surveyedAt = now()
        guard let current = lock.withLock({ filter == nil ? nil : session }) else { return }
        ledger.surveys.begin()
        defer { ledger.surveys.finish() }
        let next: SystemAudioFilter
        switch await surveyedFilter(surveyedAt: surveyedAt) {
        case .success(let (filter, note)):
            next = filter
            let isCurrent = lock.withLock {
                guard session == current else { return false }
                self.note = note.text
                noteDetails = note.details
                replaceGuards(with: note.guards, at: now())
                let stillSilent = self.filter == .hearingNothing && filter == .hearingNothing
                if !stillSilent || silencedForPlayback != note.forPlayback {
                    silencedBy = note.forPlayback ? .surveyLoud : .silenced
                    if stillSilent { markSilence() }
                }
                silencedForPlayback = note.forPlayback
                return true
            }
            if isCurrent { remember(note) }
        case .failure(let error):
            failClosed(because: error, session: current)
            return
        }
        guard let previous = lock.withLock({ session == current ? filter : nil }) else { return }
        ledger.surveys.phase("filter update")
        if next.leavesOutMore(than: previous) {
            await tighten(to: next, session: current)
            return
        }
        if next != previous {
            await loosen(to: next, from: previous, session: current)
        }
        let (released, deliver) = lock.withLock {
            () -> ([AudioSamples], (@Sendable (AudioSamples) -> Void)?) in
            guard session == current else { return ([], nil) }
            guard filter != .hearingNothing || silencedForPlayback else {
                ledger.dropped(silencedBy, held.dropAll())
                return ([], nil)
            }
            let suspectFrom = windowEventTimes.filter { $0 <= surveyedAt }.min()
            windowEventTimes.removeAll { $0 <= surveyedAt }
            let (released, dropped) = held.release(
                surveyedAt: surveyedAt,
                suspectFrom: suspectFrom,
                dropping: playbackRanges()
            )
            ledger.dropped(dropped)
            ledger.released(released.reduce(0) { $0 + $1.seconds })
            return (released, onSamples)
        }
        if let deliver {
            released.forEach(deliver)
        }
    }

    private func loosen(
        to next: SystemAudioFilter,
        from previous: SystemAudioFilter,
        session current: Int
    ) async {
        let applies = lock.withLock {
            guard session == current, filter == previous else { return false }
            guard next == .hearingNothing || !guardsUnsafe() else { return false }
            filter = next
            markSilence()
            return true
        }
        guard applies else { return }
        do {
            try await source.update(filter: next)
            Self.log(next)
        } catch {
            Self.logFailure(error)
            lock.withLock {
                if session == current, filter == next {
                    filter = previous
                    markSilence()
                }
            }
        }
    }

    private func tighten(to next: SystemAudioFilter, session current: Int) async {
        do {
            try await source.update(filter: next)
            Self.log(next)
            lock.withLock {
                if session == current {
                    filter = next
                    markSilence()
                }
            }
        } catch {
            Self.logFailure(error)
        }
        let settled = now() + HeldSystemAudio.filterSettleTime
        lock.withLock {
            if session == current { ledger.dropped(.settling, held.drop(heardBefore: settled)) }
        }
    }

    func remember(_ note: SurveyNote) {
        let line = note.logLine
        let changed = lock.withLock {
            guard loggedSurvey != line else { return false }
            loggedSurvey = line
            return true
        }
        if changed { logSurvey(line) }
    }

    func surveyedFilter(
        surveyedAt: ContinuousClock.Instant
    ) async -> Result<(SystemAudioFilter, SurveyNote), any Error> {
        switch await deadline.run({ [self] in
            ledger.surveys.phase("window list")
            let apps = try await source.listedApps()
            ledger.surveys.phase("privacy check")
            return await filter(for: apps, surveyedAt: surveyedAt)
        }) {
        case .finished(let found): .success(found)
        case .failed(let error): .failure(error)
        case .timedOut: .failure(SurveyTimedOut())
        }
    }

    private func failClosed(because error: any Error, session current: Int) {
        let reason = error is SurveyTimedOut ? "did not finish" : "failed"
        lock.withLock {
            guard session == current else { return }
            note = "silenced: the privacy check \(reason)"
            noteDetails = []
            ledger.dropped(.surveyFailed, held.dropAll())
        }
        AudioLog.logger.error("system audio survey \(reason, privacy: .public)")
    }

    func filter(
        for apps: [ListedApp],
        surveyedAt: ContinuousClock.Instant
    ) async -> (SystemAudioFilter, SurveyNote) {
        let silence = await silencedApps()
        if silence.everything {
            let text = "silenced: \(silence.reason ?? "privacy")"
            return (.hearingNothing, SurveyNote(text: text, details: silence.details))
        }
        let running = runningApps()
        let unlisted = Set(
            SystemAudioExclusions.unlistedSilencedApps(
                running: running.map(\.bundleID),
                listed: apps.map(\.bundleID),
                silenced: silence.bundleIDs
            ).map { $0.lowercased() }
        )
        let excluded = SystemAudioExclusions.processIDs(
            running: apps.map { ($0.processID, $0.bundleID) },
            silenced: silence.bundleIDs
        )
        let wanted =
            silence.whilePlaying
            + running.filter { unlisted.contains($0.bundleID.lowercased()) }
            .map(PlaybackSilence.excludedWithNoWindow)
        ledger.surveys.phase("sound processes")
        let (unmapped, loud) = checkPlayback(of: wanted, surveyedAt: surveyedAt)
        guard !wanted.isEmpty else {
            return (.leavingOut(excluded), SurveyNote(text: nil, details: silence.details))
        }
        if !unmapped.isEmpty {
            let text = "silenced: " + Array(Set(unmapped)).sorted().joined(separator: "; ")
            return (.hearingNothing, SurveyNote(text: text, details: silence.details))
        }
        if !loud.isEmpty {
            let text = "silenced: " + loud.map(\.playingLine).joined(separator: "; ")
            return (
                .hearingNothing,
                SurveyNote(text: text, details: silence.details, guards: wanted, forPlayback: true)
            )
        }
        let text = wanted.map(\.waitingLine).joined(separator: "; ")
        return (
            .leavingOut(excluded),
            SurveyNote(text: text, details: silence.details, guards: wanted)
        )
    }

    func markSilence() {
        ledger.leavingOutEverything(because: filter == .hearingNothing ? silencedBy : nil)
    }

    static func log(_ filter: SystemAudioFilter) {
        switch filter {
        case .leavingOut(let excluded):
            AudioLog.logger.log("system audio filter: leaving out \(excluded.count) apps")
        case .hearingNothing:
            AudioLog.logger.log("system audio filter: leaving out every app")
        }
    }

    static func logFailure(_ error: any Error) {
        AudioLog.logger.error(
            "system audio filter not updated: \(String(describing: error), privacy: .public)"
        )
    }
}

struct SurveyNote: Equatable, Sendable {
    var text: String?
    var details: [String] = []
    var guards: [PlaybackSilence] = []
    var forPlayback = false

    var logLine: String {
        (["system audio survey: \(text ?? "nothing silenced")"] + details).joined(separator: "; ")
    }
}

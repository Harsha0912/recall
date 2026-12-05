import AppKit
import Foundation

extension SystemAudioInput {
    func startRefreshing() {
        guard let refreshInterval else { return }
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: refreshInterval)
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
        let surveyedAt = clock()
        guard let current = lock.withLock({ filter == nil ? nil : session }) else { return }
        let next: SystemAudioFilter
        switch await surveyedFilter() {
        case .success(let (filter, note)):
            next = filter
            let isCurrent = lock.withLock {
                guard session == current else { return false }
                self.note = note.text
                noteDetails = note.details
                return true
            }
            if isCurrent { remember(note) }
        case .failure(let error):
            failClosed(because: error, session: current)
            return
        }
        guard let previous = lock.withLock({ session == current ? filter : nil }) else { return }
        if next.leavesOutMore(than: previous) {
            await tighten(to: next, session: current)
            return
        }
        if next != previous {
            do {
                try await source.update(filter: next)
                lock.withLock {
                    if session == current { filter = next }
                }
                Self.log(next)
            } catch {
                Self.logFailure(error)
            }
        }
        let (released, deliver) = lock.withLock {
            () -> ([AudioSamples], (@Sendable (AudioSamples) -> Void)?) in
            guard session == current else { return ([], nil) }
            guard filter != .hearingNothing else {
                held.dropAll()
                return ([], nil)
            }
            let suspectFrom = windowEventTimes.filter { $0 <= surveyedAt }.min()
            windowEventTimes.removeAll { $0 <= surveyedAt }
            return (held.release(surveyedAt: surveyedAt, suspectFrom: suspectFrom), onSamples)
        }
        if let deliver {
            released.forEach(deliver)
        }
    }

    private func tighten(to next: SystemAudioFilter, session current: Int) async {
        do {
            try await source.update(filter: next)
            Self.log(next)
            lock.withLock {
                if session == current { filter = next }
            }
        } catch {
            Self.logFailure(error)
        }
        let settled = clock().addingTimeInterval(HeldSystemAudio.filterSettleTime)
        lock.withLock {
            if session == current { held.drop(capturedBefore: settled) }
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

    func surveyedFilter() async -> Result<(SystemAudioFilter, SurveyNote), any Error> {
        switch await deadline.run({ [self] in
            let apps = try await source.listedApps()
            return await filter(for: apps)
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
            held.dropAll()
        }
        AudioLog.logger.error("system audio survey \(reason, privacy: .public)")
    }

    func filter(for apps: [ListedApp]) async -> (SystemAudioFilter, SurveyNote) {
        let silence = await silencedApps()
        let unlisted = SystemAudioExclusions.unlistedSilencedApps(
            running: runningBundleIDs(),
            listed: apps.map(\.bundleID),
            silenced: silence.bundleIDs
        )
        let note =
            silence.everything
            ? "silenced: \(silence.reason ?? "privacy")"
            : unlisted.isEmpty ? nil : "silenced: an excluded app plays with no window"
        guard note == nil else {
            let details = silence.everything ? silence.details : []
            return (.hearingNothing, SurveyNote(text: note, details: details))
        }
        let excluded = SystemAudioExclusions.processIDs(
            running: apps.map { ($0.processID, $0.bundleID) },
            silenced: silence.bundleIDs
        )
        return (.leavingOut(excluded), SurveyNote(text: nil))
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

    var logLine: String {
        (["system audio survey: \(text ?? "nothing silenced")"] + details).joined(separator: "; ")
    }
}

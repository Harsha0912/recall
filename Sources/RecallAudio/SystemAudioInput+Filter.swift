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
        guard let current = lock.withLock({ filter == nil ? nil : session }),
            let apps = try? await source.listedApps()
        else { return }
        let next = await filter(for: apps)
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

    func filter(for apps: [ListedApp]) async -> SystemAudioFilter {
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
        lock.withLock { self.note = note }
        guard note == nil else { return .hearingNothing }
        return .leavingOut(
            SystemAudioExclusions.processIDs(
                running: apps.map { ($0.processID, $0.bundleID) },
                silenced: silence.bundleIDs
            )
        )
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

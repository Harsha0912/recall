import Foundation

extension SystemAudioInput {
    func startWatchingOutput() {
        guard let outputWatch else {
            lock.withLock { history = OutputHistory() }
            return
        }
        let watching = outputWatch.start { [weak self] in self?.outputChanged() }
        let processes = watching ? outputWatch.processes() : nil
        let now = clock()
        lock.withLock {
            history = OutputHistory(watching: watching)
            history.record(processes, at: now, heardLive: true)
        }
    }

    func checkPlayback(
        of wanted: [PlaybackSilence],
        surveyedAt: Date
    ) -> (unmapped: [PlaybackSilence], loud: [PlaybackSilence]) {
        let processes = outputWatch?.processes()
        let now = clock()
        return lock.withLock {
            if outputWatch != nil {
                history.record(processes, at: now, heardLive: false)
            }
            history.settle(surveyStartedAt: surveyedAt, finishedAt: now)
            history.forget(settledBefore: now.addingTimeInterval(-HeldSystemAudio.longestHold - 1))
            return (
                wanted.filter { !history.isMapped($0) },
                wanted.filter { history.isLoud($0) }
            )
        }
    }

    func guardsUnsafe() -> Bool {
        guards.contains { history.isLoud($0) || !history.isMapped($0) }
    }

    func playbackRanges() -> [ClosedRange<Date>] {
        guards.flatMap { history.ranges(for: $0) }
    }

    func outputChanged() {
        guard let outputWatch else { return }
        let processes = outputWatch.processes()
        let now = clock()
        let silenced = lock.withLock { () -> Int? in
            guard filter != nil else { return nil }
            history.record(processes, at: now, heardLive: true)
            guard filter != .hearingNothing, guardsUnsafe() else { return nil }
            held.drop(overlapping: playbackRanges())
            filter = .hearingNothing
            silencedForPlayback = guards.allSatisfy { history.isMapped($0) }
            let loud = guards.filter { history.isLoud($0) }
            note =
                silencedForPlayback
                ? "silenced: " + loud.map(\.playingLine).joined(separator: "; ")
                : "silenced: " + Self.joined(Array(Set(guards.map(\.fallback))).sorted())
            return session
        }
        guard let silenced else { return }
        Task { [weak self] in await self?.applySilence(session: silenced) }
    }

    private func applySilence(session current: Int) async {
        guard lock.withLock({ session == current && filter == .hearingNothing }) else { return }
        do {
            try await source.update(filter: .hearingNothing)
            Self.log(.hearingNothing)
        } catch {
            Self.logFailure(error)
        }
    }
}

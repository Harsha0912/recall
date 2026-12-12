import Foundation

extension SystemAudioInput {
    func startWatchingOutput() {
        guard let outputWatch else {
            lock.withLock { history = OutputHistory() }
            return
        }
        lock.withLock { history = OutputHistory(watching: true) }
        let watching = outputWatch.start { [weak self] in self?.outputChanged($0) }
        guard watching else {
            lock.withLock { history = OutputHistory() }
            return
        }
        let started = now()
        let processes = outputWatch.processes()
        let finished = now()
        lock.withLock {
            history.record(processes, startedAt: started, finishedAt: finished, event: nil)
        }
    }

    func checkPlayback(
        of wanted: [PlaybackSilence],
        surveyedAt: ContinuousClock.Instant
    ) -> (unmapped: [String], loud: [PlaybackSilence]) {
        let started = now()
        let processes = outputWatch?.processes()
        let finished = now()
        return lock.withLock {
            if outputWatch != nil {
                history.record(processes, startedAt: started, finishedAt: finished, event: nil)
            }
            history.settle(surveyStartedAt: surveyedAt, finishedAt: finished)
            history.forget(settledBefore: oldestHeard(at: finished) - .seconds(1))
            return (
                wanted.filter { !history.isMapped($0) }.map(unmappedLine),
                wanted.filter { history.isLoud($0) }
            )
        }
    }

    func replaceGuards(with next: [PlaybackSilence], at time: ContinuousClock.Instant) {
        for old in guards where !next.contains(old) {
            formerGuards[old] = time
        }
        for app in next {
            formerGuards[app] = nil
        }
        guards = next
        let oldest = oldestHeard(at: time)
        formerGuards = formerGuards.filter { $0.value >= oldest }
    }

    private func oldestHeard(at time: ContinuousClock.Instant) -> ContinuousClock.Instant {
        min(time - HeldSystemAudio.longestHold, held.oldest ?? time)
    }

    func unmappedLine(_ app: PlaybackSilence) -> String {
        "\(app.name) \(app.situation), and \(history.unmappedReason(app))"
    }

    func guardsUnsafe() -> Bool {
        guards.contains { history.isLoud($0) || !history.isMapped($0) }
    }

    func playbackRanges() -> [DropStretch] {
        (guards + formerGuards.keys).flatMap { history.ranges(for: $0) }
    }

    func outputChanged(_ event: AudioOutputEvent) {
        guard let outputWatch else { return }
        let started = now()
        let processes = outputWatch.processes()
        let finished = now()
        let silenced = lock.withLock { () -> Int? in
            history.record(processes, startedAt: started, finishedAt: finished, event: event)
            guard filter != nil else { return nil }
            return silenceIfUnsafe()
        }
        guard let silenced else { return }
        Task { [weak self] in await self?.applySilence(session: silenced) }
    }

    func silenceIfUnsafe() -> Int? {
        guard guardsUnsafe() else { return nil }
        let mapped = guards.allSatisfy { history.isMapped($0) }
        if mapped {
            ledger.dropped(held.drop(overlapping: playbackRanges()))
        } else {
            ledger.dropped(.silenced, held.dropAll())
        }
        let wasSilent = filter == .hearingNothing
        if wasSilent, mapped || !silencedForPlayback { return nil }
        filter = .hearingNothing
        silencedForPlayback = mapped
        let loud = guards.filter { history.isLoud($0) }
        silencedBy =
            mapped
            ? (loud.lazy.compactMap { self.history.loudReason($0) }.first ?? .guardPlaying)
            : .silenced
        note =
            silencedForPlayback
            ? "silenced: " + loud.map(\.playingLine).joined(separator: "; ")
            : "silenced: "
                + Array(Set(guards.filter { !history.isMapped($0) }.map(unmappedLine))).sorted()
                .joined(separator: "; ")
        markSilence()
        return wasSilent ? nil : session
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

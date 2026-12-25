import Foundation

extension SystemAudioInput {
    func startWatchingOutput(session current: Int) {
        guard let outputWatch else {
            lock.withLock { history = OutputHistory() }
            return
        }
        lock.withLock { history = OutputHistory(watching: true) }
        let watching = outputWatch.start { [weak self] in
            self?.outputChanged($0, session: current)
        }
        guard watching else {
            lock.withLock { history = OutputHistory() }
            return
        }
        let started = now()
        let processes = outputWatch.processes()
        let finished = now()
        lock.withLock {
            guard session == current else { return }
            history.record(processes, startedAt: started, finishedAt: finished, event: nil)
        }
    }

    func checkPlayback(
        of wanted: [PlaybackSilence],
        surveyedAt: ContinuousClock.Instant,
        session current: Int
    ) throws -> (unmapped: [PlaybackSilence: String], loud: Set<PlaybackSilence>) {
        let started = now()
        let processes = outputWatch?.processes()
        let finished = now()
        return try lock.withLock {
            guard session == current, !Task.isCancelled else { throw CancellationError() }
            if outputWatch != nil {
                history.record(processes, startedAt: started, finishedAt: finished, event: nil)
            }
            history.settle(surveyStartedAt: surveyedAt, finishedAt: finished)
            history.forget(settledBefore: oldestHeard(at: finished) - .seconds(1))
            return (
                Dictionary(
                    wanted.filter { !history.isMapped($0) }.map { ($0, unmappedLine($0)) },
                    uniquingKeysWith: { first, _ in first }
                ),
                Set(wanted.filter { history.isLoud($0) })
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
        nameChanges.removeAll { $0.until.map { $0 < oldest } == true }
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
        let former = formerGuards.keys.flatMap { app in
            history.ranges(for: app).map { range in
                guard unnamed.contains(app), let end = unnamedSince else { return range }
                var range = range
                range.until = min(range.until ?? end, end)
                return range
            }
        }
        return guards.flatMap { history.ranges(for: $0) } + former + nameChanges
    }

    func outputChanged(_ event: AudioOutputEvent, session current: Int) {
        guard let outputWatch else { return }
        let started = now()
        let processes = outputWatch.processes()
        let finished = now()
        lock.withLock {
            guard session == current else { return }
            history.record(processes, startedAt: started, finishedAt: finished, event: event)
            guard filter != nil else { return }
            if forcedMute {
                history.compactWhileMuted(at: finished)
                return
            }
            let wasSilent = filter == .hearingNothing
            silenceIfUnsafe()
            if !wasSilent, filter == .hearingNothing { _ = scheduleFilterUpdate() }
        }
    }

    func silenceIfUnsafe() {
        guard guardsUnsafe() else { return }
        let mapped = guards.allSatisfy { history.isMapped($0) }
        if mapped {
            ledger.dropped(held.drop(overlapping: playbackRanges()))
        } else {
            ledger.dropped(.silenced, held.dropAll())
        }
        let wasSilent = filter == .hearingNothing
        if wasSilent, mapped || !silencedForPlayback { return }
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
    }
}

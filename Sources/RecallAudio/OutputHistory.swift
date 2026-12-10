import Foundation

struct OutputHistory: Sendable {
    static let leadMargin: TimeInterval = 0.25

    struct Interval: Equatable, Sendable {
        var on: Date
        var off: Date?
        var settled: Date?
        var reason: AudioDrop
    }

    private(set) var watching = false
    private(set) var readable = false
    private var known: [AudioProcess.Key: AudioProcess] = [:]
    private var live: Set<AudioProcess.Key> = []
    private var intervals: [AudioProcess.Key: [Interval]] = [:]
    private var unattributed: [Interval] = []
    private var seenOff: [AudioProcess.Key: Date] = [:]
    private var lastRead: Date?

    init(watching: Bool = false) {
        self.watching = watching
    }

    var available: Bool { watching && readable }

    mutating func record(
        _ processes: [AudioProcess]?,
        startedAt start: Date,
        finishedAt end: Date,
        event: AudioOutputEvent?
    ) {
        guard watching else {
            readable = false
            return
        }
        let previous = lastRead
        guard let processes else {
            readable = false
            if event != nil {
                unattributed.append(Interval(on: .distantPast, off: end, reason: .readFailed))
            }
            return
        }
        readable = true
        lastRead = start
        let seen = Set(processes.map(\.key))
        for process in processes {
            known[process.key] = process
            note(process, startedAt: start, finishedAt: end, previous: previous, event: event)
        }
        for gone in live.subtracting(seen) {
            if isOpen(gone) { close(gone, at: end) }
            seenOff[gone] = nil
        }
        if previous != nil || event == .list {
            noteListChange(seen: seen, since: previous ?? .distantPast, until: end, event: event)
        }
        live = seen
    }

    private mutating func noteListChange(
        seen: Set<AudioProcess.Key>,
        since: Date,
        until end: Date,
        event: AudioOutputEvent?
    ) {
        let changed = seen.symmetricDifference(live)
        let unknownOwner = changed.contains { (known[$0]?.processID ?? 0) <= 1 }
        if unknownOwner || (changed.isEmpty && event == .list) {
            unattributed.append(Interval(on: since, off: end, reason: .listChange))
            return
        }
        for key in changed where !isOpen(key) {
            intervals[key, default: []].append(Interval(on: since, off: end, reason: .listChange))
        }
    }

    private mutating func note(
        _ process: AudioProcess,
        startedAt start: Date,
        finishedAt end: Date,
        previous: Date?,
        event: AudioOutputEvent?
    ) {
        let key = process.key
        let since = event == nil ? .distantPast : (seenOff[key] ?? previous ?? .distantPast)
        let open = isOpen(key)
        if process.isRunningOutput {
            if !open {
                intervals[key, default: []].append(Interval(on: since, reason: .guardPlaying))
            }
            return
        }
        if open {
            close(key, at: end)
        } else if event == .output(objectID: process.objectID) {
            intervals[key, default: []].append(
                Interval(on: .distantPast, off: end, reason: .pulse)
            )
        }
        seenOff[key] = start
    }

    mutating func settle(surveyStartedAt start: Date, finishedAt end: Date) {
        for (key, list) in intervals {
            intervals[key] = Self.settled(list, surveyStartedAt: start, finishedAt: end)
        }
        unattributed = Self.settled(unattributed, surveyStartedAt: start, finishedAt: end)
    }

    private static func settled(
        _ list: [Interval],
        surveyStartedAt start: Date,
        finishedAt end: Date
    ) -> [Interval] {
        list.map { interval in
            var interval = interval
            if interval.settled == nil, let off = interval.off, off < start {
                interval.settled = end
            }
            return interval
        }
    }

    mutating func forget(settledBefore date: Date) {
        let keeps = { (interval: Interval) -> Bool in
            guard let settled = interval.settled else { return true }
            return settled >= date
        }
        for (key, list) in intervals {
            let kept = list.filter(keeps)
            intervals[key] = kept.isEmpty ? nil : kept
        }
        unattributed = unattributed.filter(keeps)
        known = known.filter { live.contains($0.key) || intervals[$0.key] != nil }
    }

    func isMapped(_ app: PlaybackSilence) -> Bool {
        let objects = live.compactMap { known[$0] }
        return available
            && objects.contains { app.identifies($0) && $0.watched }
            && !objects.contains { app.owns($0) && !$0.watched }
    }

    func isLoud(_ app: PlaybackSilence) -> Bool {
        loudReason(app) != nil
    }

    func loudReason(_ app: PlaybackSilence) -> AudioDrop? {
        let owned = objects(of: app).flatMap { intervals[$0] ?? [] }
        return (owned + unattributed).first { $0.settled == nil }?.reason
    }

    func unmappedReason(_ app: PlaybackSilence) -> String {
        guard available else { return "sound processes cannot be read" }
        let objects = live.compactMap { known[$0] }
        if objects.contains(where: { app.owns($0) && !$0.watched }) {
            return "its sound process cannot be watched"
        }
        return "its sound process has not been seen"
    }

    func ranges(for app: PlaybackSilence) -> [DropStretch] {
        let owned = objects(of: app).flatMap { intervals[$0] ?? [] }
        return (owned + unattributed).map { interval in
            let start =
                interval.on == .distantPast
                ? Date.distantPast : interval.on.addingTimeInterval(-Self.leadMargin)
            return DropStretch(
                range: start...(interval.settled ?? .distantFuture),
                reason: interval.reason
            )
        }
    }

    private func objects(of app: PlaybackSilence) -> [AudioProcess.Key] {
        known.values.filter { app.owns($0) }.map(\.key)
    }

    private func isOpen(_ key: AudioProcess.Key) -> Bool {
        intervals[key]?.last.map { $0.off == nil } ?? false
    }

    private mutating func close(_ key: AudioProcess.Key, at now: Date) {
        guard var list = intervals[key], !list.isEmpty else { return }
        list[list.count - 1].off = now
        intervals[key] = list
    }
}

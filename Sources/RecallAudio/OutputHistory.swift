import Foundation

struct OutputHistory: Sendable {
    static let leadMargin: TimeInterval = 0.25

    struct Interval: Equatable, Sendable {
        var on: Date
        var off: Date?
        var settled: Date?
    }

    private(set) var watching = false
    private(set) var readable = false
    private var known: [AudioProcess.Key: AudioProcess] = [:]
    private var live: Set<AudioProcess.Key> = []
    private var intervals: [AudioProcess.Key: [Interval]] = [:]

    init(watching: Bool = false) {
        self.watching = watching
    }

    var available: Bool { watching && readable }

    mutating func record(_ processes: [AudioProcess]?, at now: Date, heardLive: Bool) {
        guard watching, let processes else {
            readable = false
            return
        }
        readable = true
        let seen = Set(processes.map(\.key))
        for process in processes {
            known[process.key] = process
            live.insert(process.key)
            let open = isOpen(process.key)
            if process.isRunningOutput, !open {
                let start = heardLive ? now : .distantPast
                intervals[process.key, default: []].append(Interval(on: start))
            } else if !process.isRunningOutput, open {
                close(process.key, at: now)
            }
        }
        for gone in live.subtracting(seen) {
            live.remove(gone)
            if isOpen(gone) { close(gone, at: now) }
        }
    }

    mutating func settle(surveyStartedAt start: Date, finishedAt end: Date) {
        for (key, list) in intervals {
            intervals[key] = list.map { interval in
                var interval = interval
                if interval.settled == nil, let off = interval.off, off < start {
                    interval.settled = end
                }
                return interval
            }
        }
    }

    mutating func forget(settledBefore date: Date) {
        for (key, list) in intervals {
            let kept = list.filter { interval in
                guard let settled = interval.settled else { return true }
                return settled >= date
            }
            intervals[key] = kept.isEmpty ? nil : kept
        }
        known = known.filter { live.contains($0.key) || intervals[$0.key] != nil }
    }

    func isMapped(_ app: PlaybackSilence) -> Bool {
        available && !live.contains { known[$0].map { app.owns($0) && !$0.watched } ?? false }
    }

    func isLoud(_ app: PlaybackSilence) -> Bool {
        objects(of: app).contains { key in
            intervals[key]?.contains { $0.settled == nil } ?? false
        }
    }

    func ranges(for app: PlaybackSilence) -> [ClosedRange<Date>] {
        objects(of: app).flatMap { key in
            (intervals[key] ?? []).map { interval in
                let start =
                    interval.on == .distantPast
                    ? Date.distantPast : interval.on.addingTimeInterval(-Self.leadMargin)
                return start...(interval.settled ?? .distantFuture)
            }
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

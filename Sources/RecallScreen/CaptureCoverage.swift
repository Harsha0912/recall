import Foundation
import RecallCore
import RecallStorage

public final class CaptureCoverage: LiveCoverage, @unchecked Sendable {
    private struct Held {
        var displayID: UInt32
        var session: CaptureSessionID
        var start: Date
        var end: Date
    }

    private struct Stop {
        var reason: BlockReason
        var start: Date
        var end: Date?
    }

    static let stopsKept = 64
    static let stopsLast: TimeInterval = 86_400

    private let lock = NSLock()
    private var held: [UUID: Held] = [:]
    private var stops: [Stop] = []

    public init() {}

    package func pendingSpans(
        from start: Date,
        to end: Date,
        displayID: UInt32
    ) -> [CoverageSpan] {
        lock.withLock {
            held.values
                .filter { $0.displayID == displayID && $0.start < end && start < $0.end }
                .sorted { $0.start < $1.start }
                .map {
                    CoverageSpan(
                        start: max($0.start, start),
                        end: min($0.end, end),
                        displayID: displayID,
                        session: $0.session,
                        answer: .pending
                    )
                }
        }
    }

    func hold(
        _ key: UUID,
        displayID: UInt32,
        session: CaptureSessionID,
        from start: Date,
        through last: Date
    ) {
        let end = max(last, start).addingTimeInterval(0.001)
        lock.withLock {
            held[key] = Held(displayID: displayID, session: session, start: start, end: end)
        }
    }

    func release(_ key: UUID) {
        lock.withLock { held[key] = nil }
    }

    package func explanation(at time: Date) -> BlockReason? {
        lock.withLock {
            stops.last { $0.start <= time && ($0.end.map { time < $0 } ?? true) }?.reason
        }
    }

    func stopped(_ reason: BlockReason?, at time: Date) {
        lock.withLock {
            if let last = stops.last, last.end == nil {
                guard last.reason != reason else { return }
                stops[stops.count - 1].end = max(time, last.start)
            }
            if let reason { stops.append(Stop(reason: reason, start: time)) }
            let oldest = time.addingTimeInterval(-Self.stopsLast)
            stops.removeAll { ($0.end ?? time) < oldest }
            if stops.count > Self.stopsKept { stops.removeFirst(stops.count - Self.stopsKept) }
        }
    }

    func forgetStops(from start: Date? = nil) {
        lock.withLock {
            guard let start else {
                stops = []
                return
            }
            stops.removeAll { $0.end.map { $0 > start } ?? true }
        }
    }
}

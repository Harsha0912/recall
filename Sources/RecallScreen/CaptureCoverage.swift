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

    private let lock = NSLock()
    private var held: [UUID: Held] = [:]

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
}

import Foundation

final class MissedPictures: @unchecked Sendable, Equatable {
    typealias Instant = ContinuousClock.Instant

    static let grace: Duration = .seconds(1)
    static let spacing: Duration = .seconds(5)
    static let mostTries = 3

    private struct Change {
        var at: Instant
        var tries = 0
    }

    private let lock = NSLock()
    private var changes: [UInt32: Change] = [:]
    private var cleared: [UInt32: Change] = [:]
    private var askedAt: [UInt32: Instant] = [:]

    static func == (lhs: MissedPictures, rhs: MissedPictures) -> Bool { lhs === rhs }

    func changed(on displayID: UInt32, at time: Instant) {
        lock.withLock {
            changes[displayID] = Change(at: time)
            cleared[displayID] = nil
        }
    }

    func released(_ frames: [ScreenFrame]) {
        lock.withLock {
            for frame in frames {
                guard let change = changes[frame.displayID], frame.earliestCapture >= change.at
                else { continue }
                changes[frame.displayID] = nil
                cleared[frame.displayID] = change
            }
        }
    }

    func droppedLate(_ frame: ScreenFrame) {
        lock.withLock {
            guard let change = cleared[frame.displayID], frame.earliestCapture >= change.at
            else { return }
            changes[frame.displayID] = change
            cleared[frame.displayID] = nil
        }
    }

    func isDue(on displayID: UInt32, at time: Instant) -> Bool {
        lock.withLock {
            guard let change = changes[displayID], change.tries < Self.mostTries,
                time - change.at >= Self.grace
            else { return false }
            return askedAt[displayID].map { time - $0 >= Self.spacing } ?? true
        }
    }

    func asked(on displayID: UInt32, at time: Instant) {
        lock.withLock {
            changes[displayID]?.tries += 1
            askedAt[displayID] = time
        }
    }

    func reset() {
        lock.withLock {
            changes = [:]
            cleared = [:]
            askedAt = [:]
        }
    }
}

import Foundation
import RecallCore

final class AppWitness: @unchecked Sendable {
    static let bracket: Duration = .seconds(2)

    private struct Listing {
        var at: ContinuousClock.Instant
        var admitted: CaptureGate.Admitted
    }

    private struct Streamed {
        var shows: Set<Int32>
        var lagging: Set<Int32> = []
        var lagUntil: ContinuousClock.Instant?

        func processIDs(at time: ContinuousClock.Instant) -> Set<Int32> {
            guard let lagUntil, time < lagUntil else { return shows }
            return shows.union(lagging)
        }
    }

    private let lock = NSLock()
    private var last: [UInt32: Listing] = [:]
    private var streamed: [UInt32: Streamed] = [:]

    func apps(
        for admitted: CaptureGate.Admitted,
        displayID: UInt32,
        from start: ContinuousClock.Instant,
        listedAt time: ContinuousClock.Instant
    ) -> VisibleApps? {
        let (before, shown) = lock.withLock {
            let before = last[displayID]
            last[displayID] = Listing(at: time, admitted: admitted)
            return (before, streamed[displayID]?.processIDs(at: min(start, time)))
        }
        guard let before, let shown, before.at <= min(start, time),
            time - before.at <= Self.bracket
        else { return nil }
        return Self.apps(in: [before.admitted, admitted], streamShows: shown)
    }

    func streamMayShow(_ processIDs: Set<Int32>, on displayID: UInt32) {
        lock.withLock { _ = streamed[displayID]?.shows.formUnion(processIDs) }
    }

    func streamShows(
        _ processIDs: Set<Int32>,
        on displayIDs: [UInt32],
        since time: ContinuousClock.Instant?
    ) {
        lock.withLock {
            for displayID in displayIDs {
                guard let time, let before = streamed[displayID] else {
                    streamed[displayID] = Streamed(shows: processIDs)
                    continue
                }
                streamed[displayID] = Streamed(
                    shows: processIDs,
                    lagging: before.processIDs(at: time),
                    lagUntil: time + FrameHold<ScreenFrame>.settle
                )
            }
        }
    }

    func forget(_ displayID: UInt32) {
        lock.withLock { last[displayID] = nil }
    }

    func reset() {
        lock.withLock {
            last = [:]
            streamed = [:]
        }
    }

    static func apps(in listings: [CaptureGate.Admitted], streamShows: Set<Int32>)
        -> VisibleApps?
    {
        var bundleIDs: Set<String> = []
        var browserWindows: Set<UInt32> = []
        for listing in listings {
            guard listing.outsidePlan.isDisjoint(with: streamShows) else { return nil }
            for window in listing.windows {
                guard let bundleID = listing.bundleIDs[window.processID], !bundleID.isEmpty
                else { return nil }
                bundleIDs.insert(bundleID)
                if listing.browserProcessIDs.contains(window.processID) {
                    browserWindows.insert(window.windowID)
                }
            }
        }
        guard !bundleIDs.isEmpty, bundleIDs.count <= CoverageLimits.maxVisibleApps else {
            return nil
        }
        return VisibleApps(bundleIDs: bundleIDs.sorted(), browserWindows: browserWindows.count)
    }
}

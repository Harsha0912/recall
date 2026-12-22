import Foundation
import RecallCore

final class WantedFilter: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant

    struct Check: Equatable, Sendable {
        let plan: CaptureFilterPlan
        let startedAt: Instant
    }

    private let lock = NSLock()
    private var check: Check?
    private var keptAt: [UInt32: Instant] = [:]

    var current: Check? { lock.withLock { check } }

    func want(_ check: Check) { lock.withLock { self.check = check } }

    func replace(_ old: Check, with new: Check) -> Bool {
        lock.withLock {
            guard check == old else { return false }
            check = new
            return true
        }
    }

    func end() {
        lock.withLock {
            check = nil
            keptAt = [:]
        }
    }

    func lastKept(on displayID: UInt32) -> Instant? { lock.withLock { keptAt[displayID] } }

    func keep(
        _ frame: ScreenFrame,
        takenWith check: Check,
        at time: Instant,
        in held: HeldFrames
    ) -> Bool? {
        lock.withLock {
            guard self.check == check else { return nil }
            let kept = held.add(frame)
            if kept { keptAt[frame.displayID] = time }
            return kept
        }
    }
}

extension CaptureFilterPlan {
    enum Difference: Equatable, Sendable {
        case onlyAdds
        case hides
        case other
    }

    func difference(from earlier: CaptureFilterPlan, listed: [UInt32: Int32]) -> Difference {
        let kept = keepingClosed(shownBy: earlier, listed: listed)
        guard !kept.tightens(from: earlier) else { return .hides }
        guard isWindowByWindow, ownWindows == earlier.ownWindows else { return .other }
        return .onlyAdds
    }

    func newWindows(since shown: CaptureFilterPlan?) -> Set<UInt32> {
        shownWindowIDs.subtracting(shown?.shownWindowIDs ?? [])
    }
}

extension FrameFlow {
    enum NewWindowPicture: Sendable {
        case ready(FillTicket)
        case needsCheck
        case notNow
    }

    nonisolated func newWindowPicture(
        on displayID: UInt32,
        with check: WantedFilter.Check,
        showing windows: Set<UInt32>
    ) -> NewWindowPicture {
        let time = clock()
        guard !windows.isEmpty, wanted.current == check, !gate.isClosed,
            let place = gate.place(of: displayID)
        else { return .notNow }
        guard held.accepts(from: time, checkedFrom: check.startedAt) else {
            return held.accepts(from: time, checkedFrom: time) ? .needsCheck : .notNow
        }
        guard
            var ticket = gate.ticket(
                onDisplay: displayID,
                at: place,
                requestedAt: time,
                wanting: check.plan
            )
        else { return .needsCheck }
        guard ticket.ownWindow == nil, ticket.sight == .something,
            ticket.windows.contains(where: { windows.contains($0.windowID) })
        else { return .notNow }
        ticket.wanted = check
        return .ready(ticket)
    }

    nonisolated func endRequests() {
        wanted.end()
        held.drop(because: .filterChanging) { $0.fillTicket?.wanted != nil }
    }

    nonisolated func dropRequested(
        refusedBy plan: CaptureFilterPlan,
        listed: [UInt32: Int32],
        startedAt: ContinuousClock.Instant
    ) {
        held.drop(because: .filterChanging) { frame in
            guard let ticket = frame.fillTicket, let check = ticket.wanted,
                check.startedAt < startedAt
            else { return false }
            return plan.difference(from: check.plan, listed: listed) == .hides
                || ticket.windows.contains {
                    check.plan.windowByWindow.contains($0.processID)
                        && !plan.allows(windowID: $0.windowID, processID: $0.processID)
                }
        }
    }
}

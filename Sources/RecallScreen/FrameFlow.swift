import CoreGraphics
import RecallCore

actor FrameFlow {
    struct Surveyed: Sendable {
        var released: [ScreenFrame] = []
        var retryIn: Duration?
        var filterChanged = false
    }

    nonisolated let gate: CaptureGate
    nonisolated let held: HeldFrames
    nonisolated let ledger: FrameLedger
    nonisolated let witness = AppWitness()
    nonisolated let wanted = WantedFilter()
    private nonisolated let missed: MissedPictures?
    private let exclusions: ExclusionList
    private let now: @Sendable () -> ContinuousClock.Instant
    private var sync = FilterSync()
    private var session = 0
    private(set) var plan: CaptureFilterPlan?

    init(
        maxFramesPerSecond: Double,
        displays: Int,
        exclusions: ExclusionList,
        ledger: FrameLedger,
        listWindows: @escaping @Sendable () -> [OnScreenWindow] = OnScreenWindow.all,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        ownWindows: OwnWindows = .shared,
        missed: MissedPictures? = MissedPictures()
    ) {
        gate = CaptureGate(
            exclusions: exclusions,
            listWindows: listWindows,
            ownWindows: ownWindows,
            now: now
        )
        held = HeldFrames(
            maxFramesPerSecond: maxFramesPerSecond,
            displays: displays,
            ledger: ledger
        )
        self.ledger = ledger
        self.missed = missed
        self.exclusions = exclusions
        self.now = now
    }

    var filterNote: String? { sync.note }

    var shownPlans: [UInt32: CaptureFilterPlan] { sync.onDisplay }

    nonisolated func clock() -> ContinuousClock.Instant { now() }

    var maySurvey: Bool {
        guard sync.isFailing, let retryAt = sync.retryAt else { return true }
        return now() >= retryAt
    }

    func started(plan: CaptureFilterPlan, displays: [UInt32]) {
        session += 1
        wanted.end()
        self.plan = plan
        sync.started(on: displays, plan: plan)
        witness.streamShows(plan, on: displays, since: nil)
        gate.filters.started(plan, on: displays)
        for display in displays { gate.streamShows(plan, on: display) }
        gate.filterApplied(plan, exclusions: exclusions)
    }

    func stopped() {
        session += 1
        wanted.end()
        plan = nil
        sync.reset()
        gate.reset()
        ledger.forgetClosing()
        held.reset()
        missed?.reset()
        witness.reset()
    }

    nonisolated func fillTicket(onDisplay displayID: UInt32, at frame: CGRect) -> FillTicket? {
        gate.ticket(onDisplay: displayID, at: frame, requestedAt: now())
    }

    nonisolated func takeMissedPicture(on displayID: UInt32) -> Bool {
        let time = now()
        guard let missed, missed.isDue(on: displayID, at: time),
            held.isReady(for: displayID, at: time),
            gate.allowsPicture(on: displayID)
        else { return false }
        missed.asked(on: displayID, at: time)
        ledger.askedFor()
        return true
    }

    nonisolated func arrived(_ frame: ScreenFrame, onDisplayAt displayFrame: CGRect) -> Bool {
        ledger.received()
        if frame.origin == .stream { missed?.changed(on: frame.displayID, at: frame.heldAt) }
        guard frame.origin != .snapshot || frame.fillTicket != nil else {
            witness.forget(frame.displayID)
            ledger.dropped(.filterChanging)
            return false
        }
        let check = frame.fillTicket?.wanted
        guard check == nil || check == wanted.current else {
            ledger.dropped(.filterChanging)
            return false
        }
        switch gate.admission(
            onDisplay: frame.displayID,
            at: displayFrame,
            wanting: check?.plan
        ) {
        case .allowed(let admitted):
            let drawn = frame.drawnAt ?? frame.earliestCapture
            if admitted.ownWindow == nil,
                gate.mayShowOwnWindow(on: frame.displayID, at: displayFrame, drawn: drawn)
            {
                witness.forget(frame.displayID)
                ledger.dropped(.filterChanging)
                return false
            }
            if let token = admitted.ownWindow,
                !gate.wasApprovedWhenDrawn(
                    token,
                    at: drawn,
                    untilNow: frame.fillTicket != nil || !frame.hasDrawnTime
                )
            {
                witness.forget(frame.displayID)
                ledger.dropped(.filterChanging)
                return false
            }
            let front = gate.frontWindow(in: admitted.filter)
            if let ticket = frame.fillTicket,
                let refusal = ticket.refusal(
                    issuer: gate.identity,
                    change: gate.change,
                    displayID: frame.displayID,
                    admitted: admitted,
                    front: FrontWindowStamp(front),
                    at: now()
                )
            {
                witness.forget(frame.displayID)
                ledger.dropped(refusal)
                return refusal == .unjudgedWindow
            }
            var stamped = frame
            stamped.filter = admitted.filter
            stamped.visibility = frame.visibility.merged(with: admitted.visibility)
                .merged(with: frame.fillTicket?.visibility ?? .eligible)
            let exact = witness.apps(
                for: admitted,
                displayID: frame.displayID,
                from: frame.earliestCapture,
                listedAt: frame.heldAt
            )
            stamped.apps = exact
            stamped.shareApps = exact.flatMap {
                witness.streamable(displayID: frame.displayID, at: frame.earliestCapture, exact: $0)
            }
            stamped.arrivedFront = FrontWindowStamp(front)
            stamped.ownWindow = admitted.ownWindow
            stamped.sight = admitted.sight
            stamped.front =
                admitted.ownWindow != nil
                ? nil
                : front.map {
                    FrameFront(
                        windowID: $0.windowID,
                        place: WindowPlace(
                            processID: $0.processID,
                            frame: $0.frame,
                            title: $0.title
                        ),
                        display: displayFrame
                    )
                }
            if let check {
                let kept = wanted.keep(stamped, takenWith: check, at: now(), in: held)
                if kept == nil { ledger.dropped(.filterChanging) }
                return false
            }
            if held.add(stamped), let token = admitted.ownWindow { gate.ownWindowPictured(token) }
            return false
        case .filterChanging:
            witness.forget(frame.displayID)
            ledger.dropped(.filterChanging)
            return false
        case .unjudgedWindow:
            witness.forget(frame.displayID)
            ledger.dropped(.unjudgedWindow)
            return true
        }
    }

    nonisolated func windowAppeared(at time: ContinuousClock.Instant, of processID: Int32) {
        guard !gate.leavesOutNewWindows(of: processID) else { return }
        windowAppeared(at: time)
    }

    nonisolated func windowAppeared(at time: ContinuousClock.Instant) {
        held.windowAppeared(at: time)
    }

    func surveyed(
        startedAt: ContinuousClock.Instant,
        plan target: CaptureFilterPlan,
        displays: [UInt32],
        listed: [UInt32: Int32] = [:],
        apply: @Sendable (UInt32) async -> Bool
    ) async -> Surveyed {
        let current = session
        ledger.surveyTook(now() - startedAt)
        var state = sync
        let witness = witness
        let filters = gate.filters
        filters.learn(target)
        witness.learn(target)
        let clock = now
        let outcome = await state.sync(
            to: target,
            displays: displays,
            listed: listed,
            now: now(),
            gate: gate,
            exclusions: exclusions
        ) { display in
            witness.streamMayShow(target, on: display)
            filters.changing(to: target, on: display)
            let applied = await apply(display)
            if applied {
                witness.streamShows(target, on: [display], since: clock())
                filters.changed(to: target, on: display, at: clock())
            } else {
                filters.failedToChange(on: display)
            }
            return applied
        }
        guard current == session else { return Surveyed() }
        sync = state
        var result = Surveyed()
        var appliedAt: ContinuousClock.Instant?
        var tightened = false
        let hides = gate.waitsToHide(by: startedAt)
        switch outcome {
        case .unchanged:
            filters.settled(on: displays)
        case .adopted:
            filters.settled(on: displays)
            plan = target
        case .applied(let tighter):
            filters.settled(on: displays)
            tightened = tighter
            appliedAt = now()
            plan = target
            result.filterChanged = true
        case .failed(let delay, let tighter):
            result.retryIn = delay
            guard !tighter, !hides else {
                dropAllHeld(countingEarly: hides)
                return result
            }
            plan = target
        case .waiting(let tighter):
            guard !tighter, !hides else {
                dropAllHeld(countingEarly: hides)
                return result
            }
        }
        let heldBefore = held.count
        dropRequested(refusedBy: target, listed: listed, startedAt: startedAt)
        result.released = held.surveyFinished(
            startedAt: startedAt,
            appliedAt: hides ? now() : appliedAt,
            tightened: tightened || hides
        )
        if hides {
            gate.hid(by: startedAt)
            ledger.hidEarly(needless: !tightened, dropping: heldBefore - held.count)
        }
        gate.released(result.released)
        missed?.released(result.released)
        ledger.report()
        return result
    }

    private func dropAllHeld(countingEarly: Bool) {
        if countingEarly { ledger.droppedEarly(held.count) }
        held.dropAll(because: .filterFailed)
    }
}

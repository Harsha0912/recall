import Foundation
import RecallCore
import ScreenCaptureKit

extension FoundScreen {
    var check: WantedFilter.Check { WantedFilter.Check(plan: plan, startedAt: startedAt) }
}

actor NewWindowPictures {
    typealias Instant = ContinuousClock.Instant
    typealias Ask = @Sendable (UInt32, SCContentFilter, Date, FillTicket) -> Bool

    static let retryAfter: Duration = .milliseconds(500)
    static let spacing: Duration = .seconds(2)
    static let longestRetry: Duration = .seconds(4)
    static let quickChecks = 4

    private enum Stage { case waiting, running, ended }

    private struct Request {
        var at: Instant
        var check: WantedFilter.Check
        var misses: Int
    }

    private let flow: FrameFlow
    private let shown: [UInt32: CaptureFilterPlan]
    private let isAway: @Sendable () -> Bool
    private let lookAgain: @Sendable () async -> FoundScreen?
    private let hidesSomething: @Sendable () -> Void
    private let ask: Ask
    private let sleep: @Sendable (Duration) async throws -> Void
    private let first: CaptureFilterPlan
    private let generation: Int
    private var found: FoundScreen
    private var stage = Stage.waiting
    private var changing: Set<UInt32>
    private var requests: [UInt32: Request] = [:]
    private var checks = 0
    private var checkedAt: Instant
    private var checkIsWanted = false
    private var checking: Task<Bool, Never>?
    private var loop: Task<Void, Never>?
    private var tookPicture = false

    init?(
        flow: FrameFlow,
        found: FoundScreen,
        shown: [UInt32: CaptureFilterPlan],
        displays: [UInt32],
        isAway: @escaping @Sendable () -> Bool,
        lookAgain: @escaping @Sendable () async -> FoundScreen?,
        hidesSomething: @escaping @Sendable () -> Void,
        ask: @escaping Ask,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        guard found.plan.isWindowByWindow else { return nil }
        let onlyAdds = displays.allSatisfy { display in
            shown[display].map {
                found.plan.difference(from: $0, listed: found.listed) == .onlyAdds
            } ?? false
        }
        let isNew = displays.contains { !found.plan.newWindows(since: shown[$0]).isEmpty }
        guard onlyAdds, isNew else { return nil }
        self.flow = flow
        self.found = found
        first = found.plan
        generation = flow.gate.generation
        self.shown = shown
        self.isAway = isAway
        self.lookAgain = lookAgain
        self.hidesSomething = hidesSomething
        self.ask = ask
        self.sleep = sleep
        changing = Set(displays)
        checkedAt = found.startedAt
    }

    func begin() {
        guard stage == .waiting, !flow.gate.isClosed else { return }
        stage = .running
        flow.wanted.want(found.check)
        _ = askForPictures()
        loop = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(Self.retryAfter) } catch { return }
                await self?.step()
            }
        }
    }

    func finished(_ display: UInt32) { changing.remove(display) }

    func windowsChanged() async {
        checkIsWanted = true
        await step()
    }

    func step() async {
        guard isCurrent else {
            loop?.cancel()
            return
        }
        if askForPictures() { checkIsWanted = true }
        guard checkIsWanted, await checkAgain(), isCurrent else { return }
        _ = askForPictures()
    }

    func end() async -> Bool {
        stage = .ended
        loop?.cancel()
        for display in shown.keys where flow.wanted.lastKept(on: display) != nil {
            tookPicture = true
        }
        flow.wanted.end()
        _ = await checking?.value
        return tookPicture
    }

    private var isCurrent: Bool { stage == .running && flow.wanted.current == found.check }

    private func askForPictures() -> Bool {
        guard !isAway() else { return false }
        var needsCheck = false
        for display in changing.sorted() where isDue(display) {
            let requestedAt = Date()
            let new = found.plan.newWindows(since: shown[display])
            switch flow.newWindowPicture(on: display, with: found.check, showing: new) {
            case .notNow: break
            case .needsCheck: needsCheck = true
            case .ready(let ticket):
                guard let filter = found.makeFilter(display) else { continue }
                guard ask(display, filter, requestedAt, ticket) else { continue }
                requests[display] = Request(
                    at: ticket.requestedAt,
                    check: found.check,
                    misses: misses(on: display)
                )
                flow.ledger.askedFor()
            }
        }
        return needsCheck
    }

    private func isDue(_ display: UInt32) -> Bool {
        guard let last = requests[display] else { return true }
        guard last.check == found.check else { return true }
        let retry = min(Self.retryAfter * (1 << min(last.misses, 4)), Self.longestRetry)
        return flow.clock() - last.at >= (wasKept(last, on: display) ? Self.spacing : retry)
    }

    private func wasKept(_ request: Request, on display: UInt32) -> Bool {
        flow.wanted.lastKept(on: display).map { $0 >= request.at } ?? false
    }

    private func misses(on display: UInt32) -> Int {
        guard let last = requests[display], !wasKept(last, on: display) else { return 0 }
        return last.misses + 1
    }

    private func checkAgain() async -> Bool {
        let time = flow.clock()
        let gap = checks < Self.quickChecks ? Self.retryAfter : Self.spacing
        guard checking == nil, time - checkedAt >= gap else { return false }
        checks += 1
        checkIsWanted = false
        let look = lookAgain
        let task = Task { self.use(await look()) }
        checking = task
        return await task.value
    }

    private func use(_ next: FoundScreen?) -> Bool {
        checking = nil
        checkedAt = flow.clock()
        guard let next else {
            checkIsWanted = true
            return false
        }
        if ([first] + shown.values).contains(where: { hides($0, in: next) }) {
            stage = .ended
            let closed = flow.gate.mustHide(since: next.startedAt, generation: generation)
            let held = flow.held.count
            flow.endRequests()
            if closed { flow.ledger.closedEarly(dropping: held - flow.held.count) }
            hidesSomething()
            return false
        }
        switch next.plan.difference(from: found.plan, listed: next.listed) {
        case .onlyAdds:
            guard isCurrent, flow.wanted.replace(found.check, with: next.check) else {
                return false
            }
            found = next
            return true
        case .hides:
            stage = .ended
            flow.endRequests()
            return false
        case .other:
            if isCurrent { flow.wanted.end() }
            stage = .ended
            return false
        }
    }

    private func hides(_ earlier: CaptureFilterPlan, in next: FoundScreen) -> Bool {
        next.plan.difference(from: earlier, listed: next.listed) == .hides
    }
}

import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private final class Shoot: @unchecked Sendable {
    struct State {
        var dice: SeededDice
        var waiting: [FillTicket] = []
        var showsHidden: [Bool] = []
        var turned: Set<UInt32> = []
        var released = 0
        var heldHidden = 0
    }

    let seed: Int
    let world = WindowWorld()
    let flow: FrameFlow
    private let state: OSAllocatedUnfairLock<State>

    init(seed: Int) {
        self.seed = seed
        let world = world
        flow = FrameFlow(
            maxFramesPerSecond: 4,
            displays: 2,
            exclusions: WindowWorld.exclusions,
            ledger: FrameLedger(write: { _ in }),
            listWindows: { world.onScreen },
            now: { world.time }
        )
        state = OSAllocatedUnfairLock(
            initialState: State(dice: SeededDice(state: UInt64(seed)))
        )
    }

    var released: Int { state.withLock { $0.released } }
    var heldHidden: Int { state.withLock { $0.heldHidden } }

    func roll(_ sides: Int) -> Int { state.withLock { $0.dice.roll(sides) } }

    func look() -> FoundScreen {
        let seen = world.survey()
        state.withLock { $0.turned = [] }
        return FoundScreen(
            plan: CaptureFilterPlan.make(
                apps: seen.apps,
                windows: seen.windows,
                exclusions: WindowWorld.exclusions,
                ownProcessID: WindowWorld.ownProcessID,
                browserReads: seen.reads,
                checkedBrowserWindows: true
            ),
            startedAt: world.time,
            listed: seen.owners,
            makeFilter: { _ in SCContentFilter() }
        )
    }

    func start() async {
        world.opens(1, of: 10)
        world.opens(2, of: 20)
        await flow.started(plan: look().plan, displays: [1, 2])
        for display: UInt32 in [1, 2] {
            var frame = squareFrame(x: 10, at: 0, displayID: display)
            frame.heldAt = world.time
            _ = flow.arrived(frame, onDisplayAt: WindowWorld.screens[display] ?? .zero)
        }
    }

    private func turnExcluded() {
        let pages = world.all.filter {
            WindowWorld.browsers.contains($0.window.owner) && $0.window.page == .allowed
        }
        guard !pages.isEmpty else { return }
        let id = pages[roll(pages.count)].id
        world[id]?.page = .excluded
        state.withLock { _ = $0.turned.insert(id) }
    }

    private func change() {
        let id = UInt32(3 + roll(9))
        guard !state.withLock({ $0.turned.contains(id) }) else { return }
        switch roll(10) {
        case 0...4:
            guard world[id] == nil else { return }
            let owner = ([10, 11, 20, 20, 20, 21] as [Int32])[roll(6)]
            let page = roll(5) == 0 ? WindowWorld.Page.unread : .allowed
            world.opens(id, of: owner, page: page, on: UInt32(1 + roll(2)))
        case 5: world[id] = nil
        case 6: world.goes(id, to: .allowed)
        case 7: turnExcluded()
        default: break
        }
    }

    private func answer() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for ticket in waiting {
            if roll(5) == 0 { turnExcluded() }
            world.pass(.milliseconds(5 + roll(30)))
            take(ticket)
        }
    }

    private func take(_ ticket: FillTicket) {
        guard let screen = WindowWorld.screens[ticket.displayID],
            let contents = ticket.wanted?.plan.contents
        else { return }
        let showsHidden = world.all.contains { id, window in
            window.isOnScreen && window.frame.intersects(screen) && world.mustHide(window)
                && contents.shows(windowID: id, processID: window.owner)
        }
        let number = state.withLock { state in
            state.showsHidden.append(showsHidden)
            return state.showsHidden.count
        }
        if roll(5) == 0 { turnExcluded() }
        world.pass(.milliseconds(5 + roll(30)))
        var frame = squareFrame(x: 10, at: TimeInterval(number), displayID: ticket.displayID)
        frame.origin = .snapshot
        frame.fillTicket = ticket
        frame.heldAt = world.time
        let before = flow.held.count
        _ = flow.arrived(frame, onDisplayAt: screen)
        guard showsHidden, flow.held.count > before else { return }
        state.withLock { $0.heldHidden += 1 }
    }

    private func judge(_ frames: [ScreenFrame]) {
        for frame in frames where frame.fillTicket != nil {
            let showsHidden = state.withLock { state in
                state.released += 1
                return state.showsHidden.indices.first {
                    moment(TimeInterval($0 + 1)) == frame.capturedAt
                }.map { state.showsHidden[$0] }
            }
            #expect(showsHidden == false, "a saved picture shows a hidden window, seed \(seed)")
        }
    }

    func check() async {
        let found = look()
        let early = NewWindowPictures(
            flow: flow,
            found: found,
            shown: await flow.shownPlans,
            displays: [1, 2],
            isAway: { false },
            lookAgain: { self.look() },
            hidesSomething: {},
            ask: { _, _, _, ticket in
                self.state.withLock { $0.waiting.append(ticket) }
                return true
            },
            sleep: { _ in try await Task.sleep(for: .seconds(600)) }
        )
        let result = await flow.surveyed(
            startedAt: found.startedAt,
            plan: found.plan,
            displays: [1, 2],
            listed: found.listed
        ) { display in
            await early?.begin()
            self.answer()
            for _ in 0..<(1 + self.roll(8)) {
                self.world.pass(.milliseconds(100 + self.roll(800)))
                self.change()
                if self.roll(2) == 0 {
                    await early?.windowsChanged()
                } else {
                    await early?.step()
                }
                self.answer()
            }
            await early?.finished(display)
            return self.roll(6) != 0
        }
        _ = await early?.end()
        judge(result.released)
        #expect(flow.wanted.current == nil)
    }
}

@Test func whateverHappensNothingHiddenIsInASavedRequestedPicture() async {
    var released = 0
    var heldHidden = 0
    for seed in 1...30 {
        let shoot = Shoot(seed: seed)
        await shoot.start()
        for _ in 0..<40 {
            await shoot.check()
            shoot.world.pass(.seconds(16))
        }
        released += shoot.released
        heldHidden += shoot.heldHidden
    }
    #expect(released > 50)
    #expect(heldHidden > 20)
}

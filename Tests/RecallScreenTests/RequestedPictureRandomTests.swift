import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private struct Shot {
    var isRequested: Bool
    var hidden: Set<UInt32>
    var isChecked = false
}

private final class Shoot: @unchecked Sendable {
    struct State {
        var dice: SeededDice
        var waiting: [FillTicket] = []
        var shots: [Shot] = []
        var filters: [UInt32: FilterContents] = [:]
        var turned: Set<UInt32> = []
        var lastID: UInt32 = 2
        var released = 0
        var ordinaryReleased = 0
        var heldHidden = 0
        var ordinaryHeldHidden = 0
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
    var ordinaryReleased: Int { state.withLock { $0.ordinaryReleased } }
    var ordinaryHeldHidden: Int { state.withLock { $0.ordinaryHeldHidden } }

    func roll(_ sides: Int) -> Int { state.withLock { $0.dice.roll(sides) } }

    func look() -> FoundScreen {
        let seen = world.survey()
        let hidden = Set(world.all.filter { world.mustHide($0.window) }.map(\.id))
        state.withLock { state in
            state.turned = []
            for index in state.shots.indices
            where !state.shots[index].isRequested && !state.shots[index].isChecked {
                state.shots[index].hidden.formIntersection(hidden)
                state.shots[index].isChecked = true
            }
        }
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
        let plan = look().plan
        state.withLock { $0.filters = [1: plan.contents, 2: plan.contents] }
        await flow.started(plan: plan, displays: [1, 2])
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

    private func open() {
        guard world.all.count < 10 else { return }
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        let owner = ([10, 11, 20, 20, 20, 21] as [Int32])[roll(6)]
        let page = roll(5) == 0 ? WindowWorld.Page.unread : .allowed
        world.opens(id, of: owner, page: page, on: UInt32(1 + roll(2)))
    }

    private func change() {
        let windows = world.all
        let id = windows[roll(windows.count)].id
        let hasTurned = state.withLock { $0.turned.contains(id) }
        switch roll(10) {
        case 0...3: open()
        case 4, 5: if windows.count > 3 { world[id] = nil }
        case 6: if !hasTurned { world.goes(id, to: .allowed) }
        case 7, 8: turnExcluded()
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

    private func hidden(on display: UInt32, in contents: FilterContents) -> Set<UInt32> {
        guard let screen = WindowWorld.screens[display] else { return [] }
        return Set(
            world.all.filter { id, window in
                window.isOnScreen && window.frame.intersects(screen) && world.mustHide(window)
                    && contents.shows(windowID: id, processID: window.owner)
            }.map(\.id)
        )
    }

    private func arrives(_ shot: Shot, on display: UInt32, ticket: FillTicket? = nil) {
        guard let screen = WindowWorld.screens[display] else { return }
        let number = state.withLock { state in
            state.shots.append(shot)
            return state.shots.count
        }
        var frame = squareFrame(x: 10, at: TimeInterval(number), displayID: display)
        if let ticket {
            frame.origin = .snapshot
            frame.fillTicket = ticket
        }
        frame.heldAt = world.time
        let before = flow.held.count
        _ = flow.arrived(frame, onDisplayAt: screen)
        guard !shot.hidden.isEmpty, flow.held.count > before else { return }
        state.withLock { state in
            if shot.isRequested { state.heldHidden += 1 } else { state.ordinaryHeldHidden += 1 }
        }
    }

    private func take(_ ticket: FillTicket) {
        guard let contents = ticket.wanted?.plan.contents else { return }
        let shot = Shot(isRequested: true, hidden: hidden(on: ticket.displayID, in: contents))
        if roll(5) == 0 { turnExcluded() }
        world.pass(.milliseconds(5 + roll(30)))
        arrives(shot, on: ticket.displayID, ticket: ticket)
    }

    private func takeOrdinary() {
        for display: UInt32 in [1, 2] where roll(2) == 0 {
            guard let contents = state.withLock({ $0.filters[display] }) else { continue }
            arrives(
                Shot(isRequested: false, hidden: hidden(on: display, in: contents)),
                on: display
            )
        }
    }

    private func judge(_ frames: [ScreenFrame]) {
        for frame in frames where frame.capturedAt > moment(0) {
            let shot = state.withLock { state in
                if frame.fillTicket == nil {
                    state.ordinaryReleased += 1
                } else {
                    state.released += 1
                }
                return state.shots.indices.first {
                    moment(TimeInterval($0 + 1)) == frame.capturedAt
                }.map { state.shots[$0] }
            }
            guard let shot else {
                Issue.record("a picture without a record, seed \(seed)")
                continue
            }
            #expect(shot.isRequested || shot.isChecked, "saved before a check, seed \(seed)")
            #expect(shot.hidden.isEmpty, "a saved picture shows a hidden window, seed \(seed)")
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
                self.takeOrdinary()
            }
            let works = self.roll(6) != 0
            if works || self.roll(2) == 0 {
                self.state.withLock { $0.filters[display] = found.plan.contents }
            }
            await early?.finished(display)
            return works
        }
        _ = await early?.end()
        judge(result.released)
        #expect(flow.wanted.current == nil)
        takeOrdinary()
        if roll(3) == 0 { change() }
    }
}

@Test(.timeLimit(.minutes(3)))
func whateverHappensNothingHiddenIsInASavedPicture() async {
    var released = 0
    var heldHidden = 0
    var ordinaryReleased = 0
    var ordinaryHeldHidden = 0
    var closings = 0
    for seed in 1...30 {
        let shoot = Shoot(seed: seed)
        await shoot.start()
        for _ in 0..<40 {
            await shoot.check()
            shoot.world.pass(.seconds(16))
        }
        released += shoot.released
        heldHidden += shoot.heldHidden
        ordinaryReleased += shoot.ordinaryReleased
        ordinaryHeldHidden += shoot.ordinaryHeldHidden
        closings += shoot.flow.ledger.snapshot.earlyHides.closings
    }
    #expect(released > 50)
    #expect(heldHidden > 20)
    #expect(ordinaryReleased > 50)
    #expect(ordinaryHeldHidden > 20)
    #expect(closings > 20)
}

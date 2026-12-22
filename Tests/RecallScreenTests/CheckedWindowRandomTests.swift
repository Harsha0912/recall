import CoreGraphics
import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen

private struct Picture {
    var shown: Set<UInt32>
    var listed: [UInt32: Int32]
    var hasHidden: Bool
}

private struct Settling {
    var filter: FilterContents
    var until: ContinuousClock.Instant
}

private final class Run: @unchecked Sendable {
    let seed: Int
    let world = WindowWorld()
    let desk: NamedDesk
    private let state: OSAllocatedUnfairLock<State>

    struct State {
        var dice: SeededDice
        var isSettled = true
        var maybeOther: [UInt32: Bool] = [:]
        var earlier: [UInt32: Settling] = [:]
        var pictures: [Picture] = []
        var opens = 0
        var namedOpens = 0
        var attachedOpens = 0
        var lateChanges = 0
        var released = 0
    }

    init(seed: Int, keepsWay: Bool = false) {
        self.seed = seed
        desk = NamedDesk(world, keepsWay: keepsWay)
        state = OSAllocatedUnfairLock(
            initialState: State(dice: SeededDice(state: UInt64(seed)))
        )
    }

    var opens: Int { state.withLock { $0.opens } }
    var released: Int { state.withLock { $0.released } }
    var namedOpens: Int { state.withLock { $0.namedOpens } }
    var attachedOpens: Int { state.withLock { $0.attachedOpens } }
    var lateChanges: Int { state.withLock { $0.lateChanges } }

    func roll(_ sides: Int) -> Int { state.withLock { $0.dice.roll(sides) } }

    func settle(_ isSettled: Bool) { state.withLock { $0.isSettled = isSettled } }

    var namesEverywhere: Bool { desk[1].isWindowByWindow && desk[2].isWindowByWindow }

    func change() {
        let id = UInt32(1 + roll(9))
        settle(false)
        switch roll(12) {
        case 0...4:
            guard world[id] == nil else { return }
            let owner = ([10, 11, 20, 20, 20, 20, 21, 30] as [Int32])[roll(8)]
            let page = WindowWorld.Page.allCases[roll(3)]
            let hides = owner < 20 && roll(6) == 0
            if desk.keepsWay, roll(3) == 0, attaches(id) { return }
            world.opens(
                id,
                of: owner,
                page: page,
                title: hides ? "Private Browsing" : nil,
                on: UInt32(1 + roll(2))
            )
        case 5, 6: world[id] = nil
        case 7, 8:
            guard mayGoAnywhere(id) else { return }
            world.goes(id, to: WindowWorld.Page.allCases[roll(3)])
        case 9:
            guard mayGoAnywhere(id) else { return }
            world.goes(id, to: .allowed, title: roll(2) == 0 ? "" : "Private Browsing")
        case 10 where world[id]?.parent == nil: world[id]?.isOnScreen.toggle()
        default: break
        }
    }

    private func attaches(_ id: UInt32) -> Bool {
        let open = world.all.filter { $0.window.isOnScreen && $0.window.parent == nil }
        guard !open.isEmpty else { return false }
        let above = open[roll(open.count)]
        world.opens(
            id,
            of: above.window.owner,
            page: roll(2) == 0 ? .unread : .excluded,
            on: above.window.frame.minX < 1_000 ? 1 : 2,
            attachedTo: above.id
        )
        return true
    }

    private func mayGoAnywhere(_ id: UInt32) -> Bool {
        guard let window = world[id], window.parent != nil else { return true }
        return !WindowWorld.browsers.contains(window.owner)
    }

    func makesLateChanges() {
        guard desk.isLate else { return }
        for display: UInt32 in [1, 2] { willChange(display) }
        desk.makesLateChanges()
        state.withLock { $0.lateChanges += 1 }
    }

    func check(_ moment: String) {
        for display: UInt32 in [1, 2] {
            guard let screen = WindowWorld.screens[display] else { continue }
            let filter = desk[display]
            let isSettled = state.withLock { $0.isSettled }
            guard filter.isWindowByWindow || isSettled, desk.isOpen(display) else { continue }
            let childWindows = desk.childWindows
            let isAttached = world.all.contains {
                $0.window.isOnScreen && $0.window.parent != nil
                    && $0.window.frame.intersects(screen)
            }
            state.withLock {
                $0.opens += 1
                if filter.isWindowByWindow { $0.namedOpens += 1 }
                if filter.isWindowByWindow, isAttached { $0.attachedOpens += 1 }
            }
            for (id, window) in world.all
            where window.isOnScreen && window.frame.intersects(screen) {
                let shows = world.isPictured(
                    id,
                    window,
                    by: filter,
                    childWindows: childWindows
                )
                #expect(
                    !(shows && world.mustHide(window)),
                    "window \(id) of \(window.owner) \(moment), seed \(seed)"
                )
            }
            takePicture(on: display, screen: screen, filter: filter)
        }
    }

    private func takePicture(on display: UInt32, screen: CGRect, filter: FilterContents) {
        let time = world.time
        let isLate = roll(2) == 0
        let childWindows = desk.childWindows
        let number = state.withLock { state in
            let earlier = state.earlier[display].flatMap { $0.until > time ? $0.filter : nil }
            let drawn = isLate ? earlier ?? filter : filter
            let inside = world.all.filter {
                $0.window.isOnScreen && $0.window.frame.intersects(screen)
            }
            let shown = inside.filter {
                world.isPictured($0.id, $0.window, by: drawn, childWindows: childWindows)
            }
            state.pictures.append(
                Picture(
                    shown: Set(shown.map(\.id)),
                    listed: Dictionary(
                        uniqueKeysWithValues: inside.map { ($0.id, $0.window.owner) }
                    ),
                    hasHidden: shown.contains { world.mustHide($0.window) }
                )
            )
            return state.pictures.count - 1
        }
        desk.arrives(on: display, number: number)
    }

    func judge(_ frames: [ScreenFrame]) {
        let pictures = state.withLock { state in
            state.released += frames.count
            return state.pictures
        }
        for frame in frames {
            guard
                let index = pictures.indices.first(where: {
                    moment(TimeInterval($0)) == frame.capturedAt
                }),
                let filter = frame.filter
            else {
                Issue.record("a picture without a record, seed \(seed)")
                continue
            }
            let picture = pictures[index]
            #expect(!picture.hasHidden, "a saved picture shows a hidden window, seed \(seed)")
            guard !filter.streams.isEmpty else { continue }
            for (id, owner) in picture.listed {
                let isShown = picture.shown.contains(id)
                if filter.hides(windowID: id, processID: owner) {
                    #expect(!isShown, "window \(id) is said to be hidden, seed \(seed)")
                }
                if !filter.mayLack(windowID: id, processID: owner) {
                    #expect(isShown, "window \(id) is said to be shown, seed \(seed)")
                }
            }
        }
    }

    func answer(_ display: UInt32, target: CaptureFilterPlan) -> NamedDesk.Answer {
        let names = target.isWindowByWindow || desk[display].isWindowByWindow
        guard roll(6) == 0 else {
            state.withLock { $0.maybeOther[display] = nil }
            return .works
        }
        return state.withLock { state in
            let mayChange = names || state.maybeOther[display] == true
            if mayChange { state.maybeOther[display] = true }
            guard mayChange else { return .fails }
            return [.fails, .failsButChanges, .failsThenChanges][state.dice.roll(3)]
        }
    }

    func willChange(_ display: UInt32) {
        let settling = Settling(
            filter: desk[display],
            until: world.time + .milliseconds(1_900)
        )
        state.withLock { $0.earlier[display] = settling }
    }

    func survey() async {
        let isShort = roll(12) == 0
        let missing: Set<Int32> =
            isShort ? [([10, 11, 20, 21] as [Int32])[roll(4)]] : []
        settle(!isShort)
        let target = desk.plan(of: world.survey(missing: missing))
        let starts = desk.starts
        let result = await desk.survey(
            missing: missing,
            after: .seconds(desk.keepsWay && roll(2) == 0 ? 100 : 16),
            answer: { display in
                self.willChange(display)
                return self.answer(display, target: target)
            },
            during: { _, _ in
                self.check("during a change")
                guard self.namesEverywhere, self.roll(2) == 0 else { return }
                self.world.pass(.milliseconds(300))
                self.change()
                self.check("after a window changed during a change")
            }
        )
        judge(result.released)
        if desk.starts != starts {
            state.withLock {
                $0.isSettled = true
                $0.earlier = [:]
                $0.maybeOther = [:]
            }
        }
        check("after a check")
        let isWhole = state.withLock { $0.isSettled }
        guard result.retryIn == nil, await desk.flow.filterNote == nil, isWhole else { return }
        for display: UInt32 in [1, 2] {
            #expect(desk.isOpen(display) || world.onScreen.isEmpty, "closed, seed \(seed)")
            for (id, window) in world.all where window.isOnScreen {
                let shows = desk.shows(id, on: display)
                #expect(
                    shows != world.mustHide(window),
                    "window \(id) of \(window.owner) after a good check, seed \(seed)"
                )
            }
        }
    }
}

private func finished(seed: Int, keepsWay: Bool = false) async -> Run {
    let run = Run(seed: seed, keepsWay: keepsWay)
    run.world.opens(1, of: 10)
    run.world.opens(2, of: 20)
    await run.desk.start()
    for _ in 0..<100 {
        for _ in 0..<(1 + run.roll(3)) {
            run.change()
            if run.namesEverywhere { run.check("between checks") }
            run.world.pass(.milliseconds(200))
            if run.roll(3) == 0 { run.makesLateChanges() }
            if run.namesEverywhere { run.check("after a late change") }
        }
        await run.survey()
        run.world.pass(.milliseconds(400))
        run.check("shortly after a check")
    }
    return run
}

@Test(arguments: 1...60)
func whateverHappensNothingHiddenIsInAnOpenPicture(seed: Int) async {
    let run = await finished(seed: seed)
    #expect(run.opens > 100)
    #expect(run.released > 20)
}

@Test func nothingHiddenIsInAnOpenPictureWhenStreamsKeepTheirWay() async {
    var runs: [Run] = []
    for seed in 101...130 { runs.append(await finished(seed: seed, keepsWay: true)) }
    #expect(runs.map(\.namedOpens).reduce(0, +) > 500)
    #expect(runs.map(\.attachedOpens).reduce(0, +) > 100)
    #expect(runs.map(\.lateChanges).reduce(0, +) > 20)
    #expect(runs.map(\.released).reduce(0, +) > 500)
    #expect(runs.map { $0.desk.starts - 1 }.reduce(0, +) > 30)
}

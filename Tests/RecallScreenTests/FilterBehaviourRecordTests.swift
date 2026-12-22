import CoreGraphics
import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen

private struct Record {
    var value: UInt64 = 14_695_981_039_346_656_037

    mutating func add(_ text: String) {
        for byte in (text + "\n").utf8 {
            value = (value ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}

private func random(_ world: WindowWorld, _ dice: inout SeededDice) {
    let id = UInt32(1 + dice.roll(12))
    switch dice.roll(12) {
    case 0...3:
        guard world[id] == nil else { return }
        let page = dice.pick(WindowWorld.Page.allCases)
        let owner = dice.pick([10, 11, 20, 20, 20, 21, 30] as [Int32])
        world.opens(id, of: owner, page: page, on: UInt32(1 + dice.roll(2)))
    case 4, 5: world[id] = nil
    case 6: world.goes(id, to: dice.pick(WindowWorld.Page.allCases))
    case 7: world.goes(id, to: .allowed, title: dice.pick(["", "Private Browsing"]))
    case 8: world[id]?.isOnScreen.toggle()
    default: break
    }
}

private func plan(_ survey: WindowWorld.Survey) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: survey.apps,
        windows: survey.windows,
        exclusions: WindowWorld.exclusions,
        ownProcessID: WindowWorld.ownProcessID,
        browserReads: survey.reads
    )
}

private func describe(_ plan: CaptureFilterPlan) -> String {
    "\(plan.streamProcessIDs.sorted()) \(plan.exceptedWindowIDs.sorted())"
        + " \(plan.clearedBrowserWindows.keys.sorted())"
}

private func behaviour(seed: Int) async -> String {
    var dice = SeededDice(state: UInt64(seed))
    var record = Record()
    let world = WindowWorld()
    world.opens(1, of: 10)
    world.opens(2, of: 20)
    let ledger = FrameLedger()
    let flow = FrameFlow(
        maxFramesPerSecond: 2,
        displays: 2,
        exclusions: WindowWorld.exclusions,
        ledger: ledger,
        listWindows: { world.onScreen },
        now: { world.time }
    )
    let recent = RecentFrames()
    await flow.started(plan: plan(world.survey()), displays: [1, 2])
    for _ in 0..<120 {
        world.pass(.milliseconds(200 + dice.roll(1_500)))
        random(world, &dice)
        if dice.roll(6) == 0 { flow.windowAppeared(at: world.time) }
        for display: UInt32 in [1, 2] {
            guard let screen = WindowWorld.screens[display] else { continue }
            record.add("\(flow.gate.verdict(onDisplayAt: screen).name)")
            let ticket = flow.fillTicket(onDisplay: display, at: screen)
            record.add("ticket \(ticket.map { $0.windows.map(\.windowID) } ?? [0])")
            var frame = squareFrame(x: 10, at: 1, displayID: display)
            frame.heldAt = world.time
            record.add("arrived \(flow.arrived(frame, onDisplayAt: screen))")
        }
        guard dice.roll(2) == 0, await flow.maySurvey else { continue }
        let missing: Set<Int32> = dice.roll(15) == 0 ? [dice.pick([10, 20, 21])] : []
        let survey = world.survey(missing: missing)
        let target = plan(survey)
        let failing = Set([1, 2].filter { _ in dice.roll(7) == 0 } as [UInt32])
        let applied = OSAllocatedUnfairLock(initialState: [String]())
        let result = await flow.surveyed(
            startedAt: world.time,
            plan: target,
            displays: [1, 2],
            listed: survey.owners
        ) { display in
            let works = !failing.contains(display)
            let isOpen = WindowWorld.screens.values.contains {
                flow.gate.allowsFrame(onDisplayAt: $0)
            }
            applied.withLock { $0.append("\(display) \(works) \(isOpen) \(describe(target))") }
            return works
        }
        record.add(applied.withLock { $0.joined(separator: "|") })
        record.add("\(result.filterChanged) \(result.retryIn.map { "\($0)" } ?? "none")")
        for frame in result.released {
            recent.keep(frame)
            let hidden = world.all.map { id, window in
                frame.filter?.hides(windowID: id, processID: window.owner) == true
            }
            let front = FrontWindowJudge.block(
                windows: world.onScreen,
                ownProcessID: WindowWorld.ownProcessID,
                filter: frame.filter,
                exclusions: WindowWorld.exclusions,
                app: {
                    FrontApp(
                        processID: $0,
                        bundleID: "test.\($0)",
                        isBrowser: WindowWorld.browsers.contains($0)
                    )
                },
                read: { _, window in FrontWindowRead(title: window.title) },
                arrived: frame.arrivedFront
            )
            record.add("\(frame.displayID) \(hidden) \(front.map { "\($0.reason)" } ?? "clear")")
            record.add("\(frame.apps?.bundleIDs ?? []) \(recent.keptCount)")
        }
        let drops = ledger.snapshot.drops
        record.add(drops.keys.sorted().map { "\($0) \(drops[$0] ?? 0)" }.joined(separator: ","))
    }
    let counts = ledger.snapshot
    record.add("\(counts.received) \(counts.held) \(counts.released)")
    return String(record.value, radix: 36)
}

extension CaptureGate.Verdict {
    fileprivate var name: String {
        switch self {
        case .allowed: "allowed"
        case .filterChanging: "changing"
        case .unjudgedWindow: "unjudged"
        }
    }
}

@Test func withTheSwitchOffFiltersAndRefusalsAreAsTheyWere() async {
    var found: [String] = []
    for seed in 1...16 { found.append(await behaviour(seed: seed)) }
    let before = [
        "jzkjwy7vl6t7", "2x2sim0kyiza7", "isdf2tmrzgxn", "29f6uglfh6vj",
        "3a1pehp17t6j", "1eg3ny8xqimc3", "1x0trhib6wohh", "3oec4zs65morp",
        "2xkgatpx75mzj", "cr15snn3uol8", "2aaadg83npong", "17ttd74tid2oi",
        "28sfhaeb4akc7", "38os1wcjwkecz", "1xrczitmuik49", "3vcp87oubxs6k",
    ]
    #expect(found == before)
}

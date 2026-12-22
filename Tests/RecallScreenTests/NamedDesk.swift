import CoreGraphics
import Foundation
import RecallCore

@testable import RecallScreen

final class NamedDesk: @unchecked Sendable {
    enum Answer { case works, fails, failsButChanges }

    struct Update {
        var display: UInt32
        var target: CaptureFilterPlan
        var wasOpen: Bool
    }

    let world: WindowWorld
    let flow: FrameFlow
    let ledger = FrameLedger()
    private let lock = NSLock()
    private var filters: [UInt32: FilterContents] = [:]
    private var past: [Update] = []
    private var isOn = true

    init(_ world: WindowWorld) {
        self.world = world
        flow = FrameFlow(
            maxFramesPerSecond: 4,
            displays: 2,
            exclusions: WindowWorld.exclusions,
            ledger: ledger,
            listWindows: { world.onScreen },
            now: { world.time }
        )
    }

    var updates: [Update] { lock.withLock { past } }

    subscript(display: UInt32) -> FilterContents {
        lock.withLock {
            filters[display] ?? FilterContents(apps: [], exceptions: [], isWindowByWindow: false)
        }
    }

    func switched(on: Bool) { lock.withLock { isOn = on } }

    func plan(of survey: WindowWorld.Survey) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: survey.apps,
            windows: survey.windows,
            exclusions: WindowWorld.exclusions,
            ownProcessID: WindowWorld.ownProcessID,
            browserReads: survey.reads,
            checkedBrowserWindows: lock.withLock { isOn }
        )
    }

    @discardableResult
    func start() async -> CaptureFilterPlan {
        let first = plan(of: world.survey())
        lock.withLock { filters = [1: first.contents, 2: first.contents] }
        await flow.started(plan: first, displays: [1, 2])
        return first
    }

    func isOpen(_ display: UInt32 = 1) -> Bool { filter(display) != nil }

    func filter(_ display: UInt32 = 1) -> FilterInEffect? {
        guard let screen = WindowWorld.screens[display] else { return nil }
        return flow.fillTicket(onDisplay: display, at: screen)?.filter
    }

    func shows(_ id: UInt32, on display: UInt32 = 1) -> Bool {
        guard let window = world[id] else { return false }
        return self[display].shows(windowID: id, processID: window.owner)
    }

    @discardableResult
    func arrives(on display: UInt32 = 1, number: Int = 1) -> Bool {
        guard let screen = WindowWorld.screens[display] else { return false }
        var frame = squareFrame(x: 10, at: TimeInterval(number), displayID: display)
        frame.heldAt = world.time
        return flow.arrived(frame, onDisplayAt: screen)
    }

    @discardableResult
    func survey(
        missing: Set<Int32> = [],
        running: Set<Int32> = [10, 11, 20, 21, 30],
        after wait: Duration = .seconds(16),
        answer: @escaping @Sendable (UInt32) -> Answer = { _ in .works },
        during: @escaping @Sendable (UInt32, Bool) -> Void = { _, _ in }
    ) async -> FrameFlow.Surveyed {
        world.pass(wait)
        let seen = world.survey(missing: missing, running: running)
        let target = plan(of: seen)
        return await flow.surveyed(
            startedAt: world.time,
            plan: target,
            displays: [1, 2],
            listed: seen.owners
        ) { display in
            let update = Update(display: display, target: target, wasOpen: self.isOpen(display))
            self.lock.withLock { self.past.append(update) }
            during(display, false)
            let result = answer(display)
            if result != .fails {
                self.lock.withLock { self.filters[display] = target.contents }
            }
            during(display, true)
            return result == .works
        }
    }
}

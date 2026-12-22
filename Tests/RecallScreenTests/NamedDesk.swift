import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallScreen

final class NamedDesk: @unchecked Sendable {
    enum Answer { case works, fails, failsButChanges, failsThenChanges }

    struct Update {
        var display: UInt32
        var target: CaptureFilterPlan
        var wasOpen: Bool
    }

    let world: WindowWorld
    let ledger = FrameLedger()
    let keepsWay: Bool
    private let lock = NSLock()
    private var running: FrameFlow
    private var filters: [UInt32: FilterContents] = [:]
    private var late: [UInt32: FilterContents] = [:]
    private var past: [Update] = []
    private var isOn = true
    private var way = FilterWay()
    private var count = 0

    init(_ world: WindowWorld, keepsWay: Bool = false) {
        self.world = world
        self.keepsWay = keepsWay
        running = Self.flow(world, ledger)
        way.wants(true)
    }

    private static func flow(_ world: WindowWorld, _ ledger: FrameLedger) -> FrameFlow {
        FrameFlow(
            maxFramesPerSecond: 4,
            displays: 2,
            exclusions: WindowWorld.exclusions,
            ledger: ledger,
            listWindows: { world.onScreen },
            now: { world.time }
        )
    }

    var flow: FrameFlow { lock.withLock { running } }
    var updates: [Update] { lock.withLock { past } }
    var starts: Int { lock.withLock { count } }
    var childWindows: Bool {
        lock.withLock {
            keepsWay ? way.childWindows : filters.values.allSatisfy { !$0.isWindowByWindow }
        }
    }

    subscript(display: UInt32) -> FilterContents {
        lock.withLock {
            filters[display] ?? FilterContents(apps: [], exceptions: [], isWindowByWindow: false)
        }
    }

    func switched(on: Bool) { lock.withLock { isOn = on } }

    func plan(of survey: WindowWorld.Survey, starting: Bool = false) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: survey.apps,
            windows: survey.windows,
            exclusions: WindowWorld.exclusions,
            ownProcessID: WindowWorld.ownProcessID,
            browserReads: survey.reads,
            checkedBrowserWindows: lock.withLock {
                keepsWay ? (starting ? way.isWanted : way.namesWindows) : isOn
            }
        )
    }

    @discardableResult
    func start() async -> CaptureFilterPlan {
        let first = plan(of: world.survey(), starting: true)
        let fresh = Self.flow(world, ledger)
        let old = lock.withLock {
            defer { running = fresh }
            count += 1
            way.started(with: first, at: world.time)
            filters = [1: first.contents, 2: first.contents]
            late = [:]
            return running
        }
        await old.stopped()
        await fresh.started(plan: first, displays: [1, 2])
        return first
    }

    func isOpen(_ display: UInt32 = 1) -> Bool { filter(display) != nil }

    func filter(_ display: UInt32 = 1) -> FilterInEffect? {
        guard let screen = WindowWorld.screens[display] else { return nil }
        return flow.fillTicket(onDisplay: display, at: screen)?.filter
    }

    func shows(_ id: UInt32, on display: UInt32 = 1) -> Bool {
        guard let window = world[id] else { return false }
        return world.isPictured(id, window, by: self[display], childWindows: childWindows)
    }

    @discardableResult
    func arrives(on display: UInt32 = 1, number: Int = 1) -> Bool {
        guard let screen = WindowWorld.screens[display] else { return false }
        var frame = squareFrame(x: 10, at: TimeInterval(number), displayID: display)
        frame.heldAt = world.time
        return flow.arrived(frame, onDisplayAt: screen)
    }

    var isLate: Bool { lock.withLock { !late.isEmpty } }

    func makesLateChanges() {
        lock.withLock {
            filters.merge(late) { _, new in new }
            late = [:]
        }
    }

    private func answers(_ answer: Answer, _ display: UInt32, _ filter: FilterContents) {
        lock.withLock {
            switch answer {
            case .fails: break
            case .works, .failsButChanges:
                filters[display] = filter
                late[display] = nil
            case .failsThenChanges: late[display] = filter
            }
        }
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
        let found = FoundScreen(
            plan: target,
            startedAt: world.time,
            listed: seen.owners,
            makeFilter: { _ in SCContentFilter() }
        )
        let fitting = keepsWay ? found.fitting(childWindows: childWindows) : found
        let result = await flow.surveyed(
            startedAt: world.time,
            plan: target,
            displays: [1, 2],
            listed: seen.owners
        ) { display in
            guard fitting.makeFilter(display) != nil else { return false }
            let update = Update(display: display, target: target, wasOpen: self.isOpen(display))
            self.lock.withLock { self.past.append(update) }
            during(display, false)
            let result = answer(display)
            self.answers(result, display, target.contents)
            during(display, true)
            return result == .works
        }
        let startsOver = lock.withLock {
            keepsWay && way.startsOver(after: target, owners: seen.owners, at: world.time)
        }
        if startsOver { await start() }
        return result
    }
}

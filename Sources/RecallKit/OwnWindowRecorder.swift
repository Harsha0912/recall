import Foundation
import RecallCore
import RecallScreen
import RecallStorage

public final class OwnWindowRecorder: CaptureSource, @unchecked Sendable {
    public struct Timing: Sendable {
        public var settle: TimeInterval
        public var tick: TimeInterval

        public init(settle: TimeInterval = 1, tick: TimeInterval = 2) {
            self.settle = settle
            self.tick = tick
        }
    }

    static let longestText = 8_000

    public let name = "Recall windows"

    private struct Showing {
        var view: OwnWindowView
        var token: UUID
        var since: Date
        var heldSince: ContinuousClock.Instant?
    }

    private struct Saved {
        var moment: Moment
        var token: UUID
    }

    private struct State {
        var started = false
        var recordsScreen = false
        var mode = OwnWindowRecording.off
        var marking = false
        var view: OwnWindowView?
        var showing: Showing?
        var leftOut = false
        var rows: [UUID: [UUID]] = [:]
        var order: [UUID] = []
    }

    private let database: RecallDatabase
    private let review: OwnWindowReview
    private let windows: OwnWindows
    private let isAway: @Sendable () -> Bool
    private let timing: Timing
    private let now: @Sendable () -> Date
    private let redactor = Redactor()
    private let lock = NSLock()
    private var state = State()
    private let work = DispatchQueue(label: "io.github.harsha0912.recall.own-windows")
    private var saved: Saved?
    private var opened: (view: OwnWindowView, sources: OwnWindowReview.Sources)?

    public init(
        context: CaptureContext,
        windows: OwnWindows = .shared,
        isAway: @escaping @Sendable () -> Bool = { false },
        timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        database = context.database
        review = OwnWindowReview(context: context)
        self.windows = windows
        self.isAway = isAway
        self.timing = timing
        self.now = now
        windows.lookUpCopies { [weak self] in self?.copies(of: $0) ?? [] }
    }

    public func start() async throws {
        change { $0.started = true }
    }

    public func stop() async {
        change { $0.started = false }
        await settled()
    }

    public func apply(_ state: RecordingState) async {
        change {
            $0.recordsScreen = state.recordsScreen
            $0.mode = state.ownWindows
        }
    }

    public func discardBuffered() async {
        change { $0.view = nil }
        await settled()
    }

    public func follow(_ control: RecordingState) {
        change {
            $0.mode = control.ownWindows
            if !control.recordsScreen { $0.recordsScreen = false }
        }
    }

    public func setMarking(_ marking: Bool) {
        change { $0.marking = marking }
    }

    public func hold() {
        let token: UUID? = lock.withLock {
            guard state.showing != nil else { return nil }
            if state.showing?.heldSince == nil { state.showing?.heldSince = .now }
            return state.showing?.token
        }
        if let token { windows.hold(token) }
    }

    public func show(_ view: OwnWindowView?) {
        change { $0.view = view }
    }

    public func statusLine() async -> String {
        lock.withLock {
            guard state.mode != .off else { return "off" }
            guard state.started, state.recordsScreen else { return "paused" }
            guard state.mode.records(marking: state.marking) else { return "waiting for Marking" }
            guard state.view != nil else { return "on, none open that can be recorded" }
            return state.leftOut ? "on, leaving out the open window" : "recording"
        }
    }

    func settled() async {
        await withCheckedContinuation { continuation in
            work.async { continuation.resume() }
        }
    }

    private func change(_ edit: (inout State) -> Void) {
        let (ended, began, resumed): (Showing?, Showing?, UUID?) = lock.withLock {
            edit(&state)
            let wanted =
                state.started && state.recordsScreen && state.mode.records(marking: state.marking)
                ? state.view : nil
            if let showing = state.showing, showing.view == wanted {
                guard showing.heldSince != nil else { return (nil, nil, nil) }
                state.showing?.heldSince = nil
                return (nil, nil, showing.token)
            }
            let ended = state.showing
            state.leftOut = false
            state.showing = wanted.map { Showing(view: $0, token: UUID(), since: now()) }
            if let began = state.showing {
                windows.show(began.view.windowID, as: began.token)
            } else {
                windows.clear()
            }
            return (ended, state.showing, nil)
        }
        if let resumed { windows.resume(resumed) }
        if let ended {
            let end = now()
            work.async { self.finish(ended.token, at: end) }
        }
        if let began {
            work.async { self.noteSources(of: began.view) }
            work.asyncAfter(deadline: .now() + timing.settle) { self.begin(began) }
        }
    }

    private func isCurrent(_ token: UUID) -> Bool {
        lock.withLock { state.showing?.token == token }
    }

    private func copies(of token: UUID) -> [UUID] {
        lock.withLock { state.rows[token] } ?? []
    }

    private func noteSources(of view: OwnWindowView) {
        guard opened?.view != view else { return }
        opened = (try? review.sources(of: view)).map { (view, $0) }
    }

    private func allows(_ view: OwnWindowView, under config: RecallConfig) throws -> Bool {
        noteSources(of: view)
        guard let opened, opened.view == view, try review.allows(view, under: config, now: now())
        else {
            return false
        }
        return try !opened.sources.isMissing(from: review.sources(of: view))
    }

    private func begin(_ showing: Showing) {
        guard isCurrent(showing.token) else { return }
        do {
            guard !isAway(), try insertIfAllowed(showing, at: showing.since) else {
                leaveOut(showing.token)
                return
            }
        } catch  where BusyRetry.isBusy(error) {
            work.asyncAfter(deadline: .now() + timing.settle) { self.begin(showing) }
            return
        } catch {
            leaveOut(showing.token)
            return
        }
        guard windows.approve(showing.token) else { return }
        if heldSince(showing.token) != nil { windows.hold(showing.token) }
        work.asyncAfter(deadline: .now() + timing.tick) { self.tick(showing) }
    }

    private func tick(_ showing: Showing) {
        guard isCurrent(showing.token), let current = saved, current.token == showing.token else {
            return
        }
        if let since = heldSince(showing.token) {
            guard .now - since < OwnWindows.longestWait else {
                change { if $0.showing?.token == showing.token { $0.view = nil } }
                return
            }
            work.asyncAfter(deadline: .now() + timing.tick) { self.tick(showing) }
            return
        }
        let time = now()
        do {
            let config = try ConfigFile.load(dataDirectory: review.dataDirectory)
            guard !isAway(), try allows(showing.view, under: config),
                time.timeIntervalSince(current.moment.timestamp) <= MomentStore.longestCopy,
                try extend(current, to: time)
            else {
                leaveOut(showing.token)
                finish(showing.token, at: time)
                return
            }
            let age = time.timeIntervalSince(current.moment.timestamp)
            if config.claudeHidden.windowCopiesShownAfter == nil
                || age + 2 * timing.tick >= MomentStore.longestCopy
            {
                guard try insertIfAllowed(showing, at: time) else {
                    leaveOut(showing.token)
                    finish(showing.token, at: time)
                    return
                }
            }
        } catch  where BusyRetry.isBusy(error) {
        } catch {
            leaveOut(showing.token)
            finish(showing.token, at: time)
            return
        }
        work.asyncAfter(deadline: .now() + timing.tick) { self.tick(showing) }
    }

    private func heldSince(_ token: UUID) -> ContinuousClock.Instant? {
        lock.withLock { state.showing?.token == token ? state.showing?.heldSince : nil }
    }

    private func leaveOut(_ token: UUID) {
        windows.leaveOut(token)
        lock.withLock {
            if state.showing?.token == token { state.leftOut = true }
        }
    }

    private func insertIfAllowed(_ showing: Showing, at time: Date) throws -> Bool {
        let view = showing.view
        let token = showing.token
        let moment = Moment(
            timestamp: time,
            appName: OwnApp.name,
            bundleID: OwnApp.bundleID,
            windowTitle: redactor.redactURL(view.title),
            text: redactor.redact(String(view.text.prefix(Self.longestText))),
            source: .accessibility,
            updatedAt: max(now(), time)
        )
        let inserted = try database.inTransaction {
            let config = try ConfigFile.load(dataDirectory: review.dataDirectory)
            guard try allows(view, under: config) else { return false }
            try WindowCopyRules.settle(config, in: review.dataDirectory, database: database)
            try database.moments.insert(moment)
            return true
        }
        guard inserted else { return false }
        saved = Saved(moment: moment, token: token)
        lock.withLock {
            if state.rows[token] == nil { state.order.append(token) }
            state.rows[token, default: []].append(moment.id)
            while state.order.count > 256 { state.rows[state.order.removeFirst()] = nil }
        }
        return true
    }

    private func extend(_ current: Saved, to time: Date) throws -> Bool {
        var moment = current.moment
        moment.updatedAt = max(time, moment.updatedAt ?? moment.timestamp)
        guard try database.moments.update(moment, replacing: current.moment) else { return false }
        saved?.moment = moment
        return true
    }

    private func finish(_ token: UUID, at time: Date) {
        guard let current = saved, current.token == token else { return }
        let last = current.moment.timestamp.addingTimeInterval(MomentStore.longestCopy)
        _ = try? extend(current, to: min(time, last))
        saved = nil
    }
}

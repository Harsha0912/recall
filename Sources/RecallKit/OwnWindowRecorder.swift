import Foundation
import RecallCore
import RecallScreen
import RecallStorage

public final class OwnWindowRecorder: CaptureSource, @unchecked Sendable {
    public struct Timing: Sendable {
        public var settle: TimeInterval
        public var tick: TimeInterval
        public var afterwards: TimeInterval

        public init(
            settle: TimeInterval = 1,
            tick: TimeInterval = 2,
            afterwards: TimeInterval = 10
        ) {
            self.settle = settle
            self.tick = tick
            self.afterwards = afterwards
        }
    }

    static let longestText = 8_000

    public let name = "Recall windows"

    private struct Showing {
        var view: OwnWindowView
        var token: UUID
        var since: Date
        var held = false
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
    private let mediaFiles: LazyMediaFiles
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

    public init(
        context: CaptureContext,
        windows: OwnWindows = .shared,
        isAway: @escaping @Sendable () -> Bool = { false },
        timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        database = context.database
        mediaFiles = context.mediaFiles
        review = OwnWindowReview(context: context)
        self.windows = windows
        self.isAway = isAway
        self.timing = timing
        self.now = now
        windows.check { [weak self] in self?.stands($0) ?? false }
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
            state.showing?.held = true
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
                guard showing.held else { return (nil, nil, nil) }
                state.showing?.held = false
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
            work.asyncAfter(deadline: .now() + timing.settle) { self.begin(began) }
        }
    }

    private func isCurrent(_ token: UUID) -> Bool {
        lock.withLock { state.showing?.token == token }
    }

    private func stands(_ token: UUID) -> Bool {
        guard let rows = lock.withLock({ state.rows[token] }), !rows.isEmpty else { return false }
        return rows.allSatisfy { ((try? database.moments.rowID(for: $0)) ?? nil) != nil }
    }

    private func begin(_ showing: Showing) {
        guard isCurrent(showing.token) else { return }
        do {
            guard !isAway(), try review.allows(showing.view) else {
                leaveOut(showing.token)
                return
            }
            try insert(showing.view, token: showing.token, at: showing.since)
        } catch  where BusyRetry.isBusy(error) {
            work.asyncAfter(deadline: .now() + timing.settle) { self.begin(showing) }
            return
        } catch {
            leaveOut(showing.token)
            return
        }
        guard windows.approve(showing.token) else { return }
        if lock.withLock({ state.showing?.token == showing.token && state.showing?.held == true }) {
            windows.hold(showing.token)
        }
        work.asyncAfter(deadline: .now() + timing.tick) { self.tick(showing) }
    }

    private func tick(_ showing: Showing) {
        guard isCurrent(showing.token), let current = saved, current.token == showing.token else {
            return
        }
        let time = now()
        do {
            guard !isAway(), try review.allows(showing.view),
                time.timeIntervalSince(current.moment.timestamp) <= MomentStore.longestCopy,
                try extend(current, to: time)
            else {
                leaveOut(showing.token)
                finish(showing.token, at: time)
                return
            }
            let age = time.timeIntervalSince(current.moment.timestamp)
            let changed = ConfigFile.changedAt(in: review.dataDirectory) ?? .distantPast
            if changed >= current.moment.timestamp
                || age + 2 * timing.tick >= MomentStore.longestCopy
            {
                try insert(showing.view, token: showing.token, at: time)
            }
        } catch  where BusyRetry.isBusy(error) {
        } catch {
            leaveOut(showing.token)
            finish(showing.token, at: time)
            return
        }
        work.asyncAfter(deadline: .now() + timing.tick) { self.tick(showing) }
    }

    private func leaveOut(_ token: UUID) {
        windows.leaveOut(token)
        lock.withLock {
            if state.showing?.token == token { state.leftOut = true }
        }
    }

    private func insert(
        _ view: OwnWindowView,
        token: UUID,
        at time: Date
    ) throws {
        let moment = Moment(
            timestamp: time,
            appName: OwnApp.name,
            bundleID: OwnApp.bundleID,
            windowTitle: redactor.redactURL(view.title),
            text: redactor.redact(String(view.text.prefix(Self.longestText))),
            source: .accessibility,
            updatedAt: max(now(), time)
        )
        try database.moments.insert(moment)
        if let saved { checkAfterwards(saved.moment) }
        saved = Saved(moment: moment, token: token)
        lock.withLock {
            if state.rows[token] == nil { state.order.append(token) }
            state.rows[token, default: []].append(moment.id)
            while state.order.count > 256 { state.rows[state.order.removeFirst()] = nil }
        }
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
        checkAfterwards(saved?.moment ?? current.moment)
        saved = nil
    }

    private func checkAfterwards(_ moment: Moment) {
        work.asyncAfter(deadline: .now() + timing.afterwards) {
            do {
                guard try self.database.moments.rowID(for: moment.id) == nil else { return }
                let span = WindowCopySpan(
                    start: moment.timestamp,
                    end: moment.updatedAt ?? moment.timestamp
                )
                let files = try self.mediaFiles.store()
                for segment in try self.database.deleteCopyVideo(shownIn: span) {
                    try files.delete(segment.file)
                }
            } catch {
                return
            }
        }
    }
}

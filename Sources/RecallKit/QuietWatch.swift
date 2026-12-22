import Foundation
import os

public struct QuietStop: Equatable, Sendable {
    public enum Part: Int, Equatable, Sendable {
        case looking
        case answering
        case pictures
    }

    public var part: Part
    public var since: Date

    public init(part: Part, since: Date) {
        self.part = part
        self.since = since
    }

    public var message: String {
        let time = since.formatted(date: .omitted, time: .shortened)
        return switch part {
        case .looking:
            "Recall hasn’t looked at the screen since \(time), so recent screens may be missing"
        case .answering:
            "Part of Recall hasn’t answered since \(time), so some recording may be missing"
        case .pictures:
            "Recall has had no pictures since \(time), though the screen has changed"
        }
    }
}

public final class QuietWatch: Sendable {
    public struct Expected: Equatable, Sendable {
        public var text: Bool
        public var pictures: Bool

        public init(text: Bool = false, pictures: Bool = false) {
            self.text = text
            self.pictures = pictures
        }
    }

    public struct Limits: Sendable {
        public var looking: Duration
        public var answering: Duration
        public var pictures: Duration
        public var changesWithoutPictures: Int
        public var check: Duration

        public init(
            looking: Duration = .seconds(60),
            answering: Duration = .seconds(60),
            pictures: Duration = .seconds(180),
            changesWithoutPictures: Int = 3,
            check: Duration = .seconds(10)
        ) {
            self.looking = looking
            self.answering = answering
            self.pictures = pictures
            self.changesWithoutPictures = changesWithoutPictures
            self.check = check
        }

        public static func standard(captureInterval: TimeInterval) -> Limits {
            Limits(looking: .seconds(min(86_400, max(60, captureInterval * 3))))
        }
    }

    private struct State {
        var limits: Limits
        var expected = Expected()
        var looked: SuspendingClock.Instant
        var asked: SuspendingClock.Instant?
        var pictured: SuspendingClock.Instant
        var checked: SuspendingClock.Instant
        var pictures: (@Sendable () -> Int)?
        var pictureCount = 0
        var changed = false
        var changes = 0
        var stop: QuietStop?
        var timer: (any DispatchSourceTimer)?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.quiet-watch")
    private let isAway: @Sendable () -> Bool
    private let now: @Sendable () -> SuspendingClock.Instant
    private let onChange: @Sendable (QuietStop?) -> Void

    public init(
        limits: Limits = Limits(),
        isAway: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> SuspendingClock.Instant = { .now },
        onChange: @escaping @Sendable (QuietStop?) -> Void
    ) {
        let start = now()
        state = OSAllocatedUnfairLock(
            uncheckedState: State(limits: limits, looked: start, pictured: start, checked: start)
        )
        self.isAway = isAway
        self.now = now
        self.onChange = onChange
    }

    deinit {
        state.withLock { $0.timer?.cancel() }
    }

    public func start() {
        let check = state.withLock { $0.limits.check } / .seconds(1)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + check,
            repeating: check,
            leeway: .milliseconds(Int(check * 200))
        )
        timer.setEventHandler { [weak self] in self?.check() }
        state.withLockUnchecked {
            $0.timer?.cancel()
            $0.timer = timer
        }
        timer.activate()
    }

    public func use(limits: Limits, pictures: (@Sendable () -> Int)?) {
        let time = now()
        state.withLock {
            $0.limits = limits
            $0.pictures = pictures
            $0.expected = Expected()
            $0.asked = nil
            Self.startOver(&$0, at: time)
        }
    }

    public func expect(_ expected: Expected) {
        let time = now()
        let cleared = state.withLock {
            guard $0.expected != expected else { return false }
            if expected.text, !$0.expected.text {
                $0.looked = time
                if $0.asked != nil { $0.asked = time }
            }
            if expected.pictures != $0.expected.pictures {
                $0.pictured = time
                $0.changes = 0
                $0.changed = false
            }
            $0.expected = expected
            guard !expected.text, $0.stop != nil else { return false }
            $0.stop = nil
            return true
        }
        if cleared { onChange(nil) }
    }

    public func reported(_ report: ScreenTextSource.Report) {
        let time = now()
        state.withLock {
            $0.looked = time
            switch report {
            case .captured(.saved, _), .captured(.updated, _): $0.changed = true
            default: break
            }
        }
    }

    public func asked() {
        let time = now()
        state.withLock { if $0.asked == nil { $0.asked = time } }
    }

    public func answered() {
        state.withLock { $0.asked = nil }
    }

    public func ask<Answer: Sendable>(
        _ read: @escaping @Sendable () async -> Answer,
        then use: @escaping @MainActor (Answer) -> Void
    ) {
        asked()
        Task.detached {
            let answer = await read()
            self.answered()
            await use(answer)
        }
    }

    public var current: QuietStop? { state.withLock { $0.stop } }

    var isWaiting: Bool { state.withLock { $0.asked != nil } }

    func check() {
        let time = now()
        let away = isAway()
        let count = state.withLock { $0.pictures }?()
        let change = state.withLock { state -> QuietStop?? in
            let late = time - state.checked > state.limits.check * 3
            state.checked = time
            if away || late { Self.startOver(&state, at: time) }
            if let count, count != state.pictureCount {
                state.pictureCount = count
                state.pictured = time
                state.changes = 0
            } else if state.changed {
                state.changes += 1
            }
            state.changed = false
            let found = Self.stop(in: state, at: time)
            guard found?.part != state.stop?.part else { return nil }
            state.stop = found
            return .some(found)
        }
        if let change { onChange(change) }
    }

    private static func startOver(_ state: inout State, at time: SuspendingClock.Instant) {
        state.looked = time
        state.pictured = time
        state.changes = 0
        state.changed = false
        if state.asked != nil { state.asked = time }
    }

    private static func stop(in state: State, at time: SuspendingClock.Instant) -> QuietStop? {
        func stop(_ part: QuietStop.Part, _ start: SuspendingClock.Instant) -> QuietStop {
            QuietStop(part: part, since: Date().addingTimeInterval(-((time - start) / .seconds(1))))
        }
        guard state.expected.text else { return nil }
        if time - state.looked >= state.limits.looking { return stop(.looking, state.looked) }
        if let asked = state.asked, time - asked >= state.limits.answering {
            return stop(.answering, asked)
        }
        if state.expected.pictures, state.pictures != nil,
            state.changes >= state.limits.changesWithoutPictures,
            time - state.pictured >= state.limits.pictures
        {
            return stop(.pictures, state.pictured)
        }
        return nil
    }
}

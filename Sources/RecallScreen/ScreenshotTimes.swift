import Foundation
import os

final class ScreenshotTimes: Sendable {
    typealias Instant = SuspendingClock.Instant

    enum Change: CaseIterable, Sendable {
        case running, recent, none

        var name: String {
            switch self {
            case .running: "during a filter change"
            case .recent: "just after one"
            case .none: "with none running"
            }
        }
    }

    struct Request: Sendable {
        let id: UUID
        let at: Instant
        let change: Change
    }

    static let recently: Duration = .seconds(2)
    static let limit: Duration = SteadyCadence.slowest
    static let overdue: Duration = .seconds(2)
    static let longestChange: Duration = .seconds(20)
    static let logInterval: Duration = .seconds(120)

    private struct Answers {
        var took: [Duration] = []
        var failed = 0

        var isEmpty: Bool { took.isEmpty && failed == 0 }
    }

    private struct State {
        var changing: [UUID: Instant] = [:]
        var changedAt: Instant?
        var waiting: [UUID: Request] = [:]
        var answers: [Change: Answers] = [:]
        var since: Instant?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> Instant
    private let write: @Sendable (String) -> Void

    init(
        now: @escaping @Sendable () -> Instant = { SuspendingClock.now },
        write: @escaping @Sendable (String) -> Void = FrameLedger.log
    ) {
        self.now = now
        self.write = write
    }

    func changeStarted() -> UUID {
        let (id, time) = (UUID(), now())
        state.withLock { $0.changing[id] = time }
        return id
    }

    func changeEnded(_ id: UUID) {
        let time = now()
        state.withLock {
            guard $0.changing.removeValue(forKey: id) != nil else { return }
            $0.changedAt = time
        }
    }

    func asked() -> Request {
        let time = now()
        return state.withLock { state in
            state.changing = state.changing.filter { time - $0.value < Self.longestChange }
            let isRecent = state.changedAt.map { time - $0 < Self.recently } ?? false
            let request = Request(
                id: UUID(),
                at: time,
                change: !state.changing.isEmpty ? .running : isRecent ? .recent : .none
            )
            state.waiting[request.id] = request
            state.since = state.since ?? time
            return request
        }
    }

    func answered(_ request: Request, worked: Bool) {
        let time = now()
        let line: String? = state.withLock { state in
            guard state.waiting.removeValue(forKey: request.id) != nil else { return nil }
            if worked {
                state.answers[request.change, default: Answers()].took.append(time - request.at)
            } else {
                state.answers[request.change, default: Answers()].failed += 1
            }
            guard let since = state.since, time - since >= Self.logInterval else { return nil }
            defer {
                state.answers = [:]
                state.since = time
            }
            return Self.line(state.answers, waiting: Array(state.waiting.values), at: time)
        }
        if let line { write(line) }
    }

    private static func line(
        _ answers: [Change: Answers],
        waiting: [Request],
        at time: Instant
    ) -> String {
        let parts = Change.allCases.compactMap { change -> String? in
            let found = answers[change] ?? Answers()
            let late = waiting.count { $0.change == change && time - $0.at >= overdue }
            guard !found.isEmpty || late > 0 else { return nil }
            var words = ["\(change.name) \(found.took.count) answered"]
            let took = found.took.sorted()
            if let longest = took.last {
                words.append("middle \(milliseconds(took[took.count / 2]))")
                words.append("slowest tenth from \(milliseconds(took[took.count * 9 / 10]))")
                words.append("longest \(milliseconds(longest))")
                words.append(
                    "\(took.count { $0 > limit }) over \(milliseconds(limit))"
                )
            }
            if found.failed > 0 { words.append("\(found.failed) failed") }
            if late > 0 { words.append("\(late) still waiting") }
            return words.joined(separator: ", ")
        }
        return "screenshot times: " + parts.joined(separator: "; ")
    }

    private static func milliseconds(_ duration: Duration) -> String {
        "\(Int((duration / .milliseconds(1)).rounded())) ms"
    }
}

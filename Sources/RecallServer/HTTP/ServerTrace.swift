import Foundation
import os

final class ServerTrace: Sendable {
    @TaskLocal static var current: ServerTrace?

    private struct State {
        var lines: [String] = []
        var pending: [String: ContinuousClock.Instant] = [:]
        var probing = true
    }

    private let start = ContinuousClock.now
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let connections = OSAllocatedUnfairLock(initialState: 0)

    private func stamp(_ date: ContinuousClock.Instant = .now) -> String {
        let parts = start.duration(to: date).components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return String(format: "%7.3f", seconds)
    }

    func mark(_ text: String) {
        let line = stamp() + " " + text
        state.withLock { $0.lines.append(line) }
    }

    func nextConnection() -> Int {
        connections.withLock {
            $0 += 1
            return $0
        }
    }

    func probe(_ queues: [(String, @Sendable (@escaping @Sendable () -> Void) -> Void)]) {
        Thread.detachNewThread { [self] in
            while state.withLock({ $0.probing }) {
                for (name, run) in queues {
                    let sent = ContinuousClock.now
                    let free = state.withLock { state in
                        guard state.pending[name] == nil else { return false }
                        state.pending[name] = sent
                        return true
                    }
                    guard free else { continue }
                    run { [self] in
                        let late = sent.duration(to: .now)
                        state.withLock { $0.pending[name] = nil }
                        if late > .milliseconds(200) { mark("LATE \(name) by \(late)") }
                    }
                }
                usleep(50_000)
            }
        }
    }

    func finish() -> [String] {
        state.withLock { state in
            state.probing = false
            return state.lines + state.pending.map { "STILL WAITING \($0.key) since \(stamp($0.value))" }
        }
    }
}

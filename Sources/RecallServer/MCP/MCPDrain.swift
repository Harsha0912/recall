import Foundation
import os

public final class MCPDrain: Sendable {
    private enum Phase: Sendable { case idle, busy, stopping, finished }

    private let phase = OSAllocatedUnfairLock(initialState: Phase.idle)
    private let finish: @Sendable () -> Void

    public init(finish: @escaping @Sendable () -> Void) {
        self.finish = finish
    }

    public func stop(grace: TimeInterval, queue: DispatchQueue = .global(qos: .utility)) {
        let next = phase.withLock { phase -> Phase? in
            switch phase {
            case .idle: phase = .finished
            case .busy: phase = .stopping
            case .stopping, .finished: return nil
            }
            return phase
        }
        switch next {
        case .finished?: finish()
        case .stopping?:
            queue.asyncAfter(deadline: .now() + max(grace, 0)) { [self] in
                if settle(from: .stopping) { finish() }
            }
        default: return
        }
    }

    func begin() -> Bool {
        phase.withLock { phase in
            guard phase == .idle else { return false }
            phase = .busy
            return true
        }
    }

    func end() {
        if settle(from: .stopping) {
            finish()
            return
        }
        _ = phase.withLock { phase in
            guard phase == .busy else { return false }
            phase = .idle
            return true
        }
    }

    private func settle(from expected: Phase) -> Bool {
        phase.withLock { phase in
            guard phase == expected else { return false }
            phase = .finished
            return true
        }
    }
}

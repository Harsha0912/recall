import Foundation
import os

final class RequestTurns: Sendable {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct State {
        var free: Int
        var nextID: UInt64 = 0
        var waiting: [Waiter] = []
        var left: Set<UInt64> = []
    }

    let limit: Int
    private let state: OSAllocatedUnfairLock<State>

    init(limit: Int) {
        self.limit = max(1, limit)
        state = OSAllocatedUnfairLock(initialState: State(free: self.limit))
    }

    var counts: String { state.withLock { "free \($0.free) waiting \($0.waiting.count)" } }

    var waitingCount: Int { state.withLock { $0.waiting.count } }

    func whileHeld<Value: Sendable>(
        _ work: @Sendable () async throws -> Value
    ) async throws -> Value {
        guard await take() else { throw CancellationError() }
        defer { giveBack() }
        try Task.checkCancellation()
        return try await work()
    }

    private func take() async -> Bool {
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        defer { state.withLock { _ = $0.left.remove(id) } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer = state.withLock { state -> Bool? in
                    if state.left.remove(id) != nil { return false }
                    guard state.free > 0 else {
                        state.waiting.append(Waiter(id: id, continuation: continuation))
                        return nil
                    }
                    state.free -= 1
                    return true
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            leave(id)
        }
    }

    private func leave(_ id: UInt64) {
        let waiter = state.withLock { state -> Waiter? in
            guard let index = state.waiting.firstIndex(where: { $0.id == id }) else {
                state.left.insert(id)
                return nil
            }
            return state.waiting.remove(at: index)
        }
        waiter?.continuation.resume(returning: false)
    }

    private func giveBack() {
        let next = state.withLock { state -> Waiter? in
            guard state.waiting.isEmpty else { return state.waiting.removeFirst() }
            state.free += 1
            return nil
        }
        next?.continuation.resume(returning: true)
    }
}

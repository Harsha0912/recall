import Foundation
import os

struct CaptureDeadline: Sendable {
    var start: Duration = .seconds(15)
    var stop: Duration = .seconds(5)
    var refresh: Duration = .seconds(20)
    var startsAfterInterruption: [Duration] = [.seconds(5), .seconds(10)]
    var stopAfterInterruption: Duration = .seconds(2)
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func run<Value: Sendable>(
        within limit: Duration,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let answer = FirstCaptureAnswer<Value>()
        let working = Task {
            do {
                answer.give(.success(try await work()))
            } catch {
                answer.give(.failure(error))
            }
        }
        let timer = Task { [sleep] in
            do {
                try await sleep(limit)
                answer.give(.failure(FrameSourceError.notAnswering))
            } catch {}
        }
        defer {
            working.cancel()
            timer.cancel()
        }
        return try await withTaskCancellationHandler {
            try await answer.value()
        } onCancel: {
            working.cancel()
        }
    }

    func watch(within limit: Duration, _ late: @escaping @Sendable () async -> Void) -> Task<
        Void, Never
    > {
        Task { [sleep] in
            do { try await sleep(limit) } catch { return }
            guard !Task.isCancelled else { return }
            await late()
        }
    }
}

private final class FirstCaptureAnswer<Value: Sendable>: Sendable {
    private struct State {
        var answer: Result<Value, any Error>?
        var waiting: CheckedContinuation<Value, any Error>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func give(_ answer: Result<Value, any Error>) {
        let waiting = state.withLock { state -> CheckedContinuation<Value, any Error>? in
            guard state.answer == nil else { return nil }
            state.answer = answer
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume(with: answer)
    }

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<Value, any Error>? in
                if state.answer == nil { state.waiting = continuation }
                return state.answer
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}

import Foundation

enum StopDeadline {
    static func finishes(
        _ work: Task<Void, Never>,
        within seconds: TimeInterval,
        wait: @escaping @Sendable (TimeInterval) async throws -> Void
    ) async -> Bool {
        let first = FirstAnswer()
        let timer = Task {
            do {
                try await wait(seconds)
                first.answer(false)
            } catch {}
        }
        Task {
            await work.value
            timer.cancel()
            first.answer(true)
        }
        return await first.value()
    }
}

private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answered: Bool?
    private var waiting: CheckedContinuation<Bool, Never>?

    func answer(_ value: Bool) {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard answered == nil else { return nil }
            answered = value
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: value)
    }

    func value() async -> Bool {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool? in
                if let answered { return answered }
                waiting = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

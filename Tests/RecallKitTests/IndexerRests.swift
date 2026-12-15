import Foundation

final class IndexerRests: @unchecked Sendable {
    static let patience = 10

    private let lock = NSLock()
    private var count = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async {
        record()
        try? await Task.sleep(for: duration)
    }

    func record() {
        let woken = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            count += 1
            defer { waiting = [] }
            return waiting
        }
        for continuation in woken {
            continuation.resume()
        }
    }

    func until(_ condition: () async throws -> Bool) async rethrows {
        for _ in 0..<Self.patience {
            let seen = lock.withLock { count }
            if try await condition() {
                return
            }
            await rest(after: seen)
        }
    }

    private func rest(after seen: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let rested = lock.withLock { () -> Bool in
                guard count == seen else { return true }
                waiting.append(continuation)
                return false
            }
            if rested {
                continuation.resume()
            }
        }
    }
}

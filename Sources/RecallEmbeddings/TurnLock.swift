actor TurnLock {
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init() {}

    func acquire() async {
        guard taken else {
            taken = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func whileHeld<Value: Sendable>(_ work: @Sendable () async throws -> Value) async throws
        -> Value
    {
        await acquire()
        do {
            let value = try await work()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    func release() {
        if waiting.isEmpty {
            taken = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

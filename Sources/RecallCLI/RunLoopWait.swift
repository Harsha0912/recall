import Foundation

enum RunLoopWait {
    static func run<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) throws
        -> Value
    {
        let box = ResultBox<Value>()
        Task {
            do {
                box.finish(.success(try await work()))
            } catch {
                box.finish(.failure(error))
            }
        }
        while true {
            if let result = box.result {
                return try result.get()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }
}

private final class ResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Value, Error>?

    var result: Result<Value, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        defer { lock.unlock() }
        stored = result
    }
}

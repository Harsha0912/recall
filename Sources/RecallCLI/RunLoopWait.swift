import Foundation

/// Runs async work from a plain (non-async) command and waits for it while
/// the main run loop keeps running.
///
/// The visual record's front-window check asks `NSWorkspace` which app is
/// in front, and macOS only updates that answer while the main run loop
/// runs. `swift run`'s async main would leave it frozen at launch.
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

/// Holds the result until the waiting loop picks it up.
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

import Foundation

enum SurveyOutcome<Value: Sendable>: Sendable {
    case finished(Value)
    case failed(any Error)
    case timedOut
}

struct SurveyTimedOut: Error, CustomStringConvertible {
    var description: String { "the privacy check did not finish" }
}

struct SurveyDeadline: Sendable {
    var timeout: Duration = .seconds(5)
    var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    func run<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) async -> SurveyOutcome<Value> {
        let race = Race<Value>()
        let outcome = await withCheckedContinuation { continuation in
            race.begin(continuation)
            race.add(
                Task {
                    do {
                        race.finish(.finished(try await work()))
                    } catch {
                        race.finish(.failed(error))
                    }
                }
            )
            race.add(
                Task { [sleep, timeout] in
                    await sleep(timeout)
                    race.finish(.timedOut)
                }
            )
        }
        race.cancelAll()
        return outcome
    }
}

private final class Race<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SurveyOutcome<Value>, Never>?
    private var tasks: [Task<Void, Never>] = []

    func begin(_ continuation: CheckedContinuation<SurveyOutcome<Value>, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func add(_ task: Task<Void, Never>) {
        lock.withLock { tasks.append(task) }
    }

    func finish(_ outcome: SurveyOutcome<Value>) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: outcome)
    }

    func cancelAll() {
        lock.withLock { tasks }.forEach { $0.cancel() }
    }
}

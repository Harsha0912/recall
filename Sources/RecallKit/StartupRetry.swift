import Foundation
import RecallStorage

public struct StartupRetry: Sendable {
    public static let transientKeychainStatuses: Set<Int32> = [-25308, -25291, -25294]

    public var delays: [TimeInterval]
    public var wait: @Sendable (TimeInterval) async throws -> Void

    public init(
        delays: [TimeInterval] = [2, 4, 8, 15, 30, 30, 30, 30],
        wait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.delays = delays
        self.wait = wait
    }

    public static func isTransient(_ error: any Error) -> Bool {
        if case StorageError.keychain(let status) = error {
            return transientKeychainStatuses.contains(status)
        }
        return false
    }

    public func run<Value: Sendable>(
        interactive: Bool = true,
        onRetry: @Sendable (Int, TimeInterval, any Error) async -> Void = { _, _, _ in },
        onGiveUp: @Sendable (any Error) async -> Void = { _ in },
        _ attempt: @Sendable (_ interactive: Bool) async throws -> Value
    ) async throws -> Value {
        var tries = 0
        while true {
            do {
                return try await attempt(interactive && tries == 0)
            } catch {
                guard Self.isTransient(error), tries < delays.count else {
                    await onGiveUp(error)
                    throw error
                }
                let delay = delays[tries]
                tries += 1
                await onRetry(tries, delay, error)
                try await wait(delay)
            }
        }
    }
}

import Foundation
import os

public final class CleanupRemovals: Sendable {
    private let removed = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public func note() {
        removed.withLock { $0 = true }
    }

    @MainActor
    public func closing<Report: Sendable>(
        _ close: @MainActor () -> Void,
        after work: @MainActor () async throws -> Report
    ) async throws -> Report {
        defer { if removed.withLock({ $0 }) { close() } }
        return try await work()
    }
}

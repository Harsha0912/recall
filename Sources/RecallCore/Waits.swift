import Foundation

public enum Waits {
    public static let seconds: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    public static let secondsUnlessCancelled: @Sendable (TimeInterval) async -> Void = {
        try? await Task.sleep(for: .seconds($0))
    }
    public static let oneSecond: @Sendable () async throws -> Void = {
        try await Task.sleep(for: .seconds(1))
    }
    public static let duration: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    public static let durationUnlessCancelled: @Sendable (Duration) async -> Void = {
        try? await Task.sleep(for: $0)
    }
}

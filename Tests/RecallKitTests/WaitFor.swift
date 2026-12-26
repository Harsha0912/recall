import Foundation
import Testing

struct WaitRanOut: Error {}

func waitFor(
    within seconds: Double = 180,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    if try await condition() { return }
    Issue.record("Still waiting after \(seconds) seconds", sourceLocation: sourceLocation)
    throw WaitRanOut()
}

import Foundation
import Testing

@testable import RecallScreen

@Test func aWindowListAnsweredAfterItWasGivenUpIsNotUsed() async throws {
    let (answers, answer) = AsyncStream<Void>.makeStream()
    let (asked, ask) = AsyncStream<Void>.makeStream()
    let listing = Task {
        try await listingUnlessGivenUp {
            ask.finish()
            await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
                Task.detached {
                    for await _ in answers {}
                    waiting.resume()
                }
            }
            return 1
        }
    }
    for await _ in asked {}
    listing.cancel()
    answer.finish()
    await #expect(throws: CancellationError.self) { try await listing.value }
    #expect(try await listingUnlessGivenUp { 2 } == 2)
}

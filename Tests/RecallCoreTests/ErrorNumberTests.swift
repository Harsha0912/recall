import Foundation
import RecallCore
import Testing

@Test func anErrorInTheLogIsOnlyItsDomainAndNumber() {
    let error = NSError(
        domain: "example.stream",
        code: -3808,
        userInfo: [
            NSLocalizedDescriptionKey: "Private window title",
            NSFilePathErrorKey: "/private/example",
            NSUnderlyingErrorKey: CocoaError(.fileNoSuchFile),
        ]
    )
    #expect(errorNumber(error) == "example.stream -3808")
}

import Foundation
import Testing

@testable import RecallCore

/// Web pages render `&nbsp;` as U+00A0. The password and bearer rules only
/// allow ASCII space or tab, so a non-breaking space hides the secret.
struct InterrogateNonBreakingSpaceTests {
    @Test(arguments: [
        ("Password:\u{00A0}hunter2", "hunter2"),
        ("my password is\u{00A0}hunter2", "hunter2"),
        ("Authorization: Bearer\u{00A0}" + "q9Xv2LmT" + "7rB4nW8kZ1pF6sJ3", "q9Xv2LmT" + "7rB4nW8kZ1pF6sJ3"),
    ])
    func secretAfterNonBreakingSpaceIsMasked(input: String, secret: String) {
        let result = Redactor().redact(input)
        #expect(!result.contains(secret))
        #expect(result.contains("[REDACTED:"))
    }
}

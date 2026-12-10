import Foundation
import Testing

@testable import RecallCore

/// A JSON string can hold an escaped quote. The quoted-password branch ends
/// at the escaped quote, so the rest of the password is stored.
struct InterrogateEscapedQuotePasswordTests {
    @Test func jsonPasswordWithEscapedQuoteIsFullyMasked() {
        let input = #"{"password": "abc\"def123"}"#
        let result = Redactor().redact(input)
        #expect(!result.contains("def123"))
        #expect(result == #"{"password": [REDACTED:password]}"#)
    }
}

import Foundation
import Testing

@testable import RecallCore

/// A number just before a card can steal the card's first groups into a
/// false "card", leaving the real card's remaining digits unmasked.
struct InterrogateCardPrefixStealsGroupsTests {
    @Test(arguments: [
        "415-555-0005\n5555 5555 5555 4444",
        "415-555-0005\n5555\n5555\n5555\n4444",  // checkout boxes joined by newlines
    ])
    func cardAfterPhoneNumberIsFullyMasked(input: String) {
        let card = "5555" + "5555" + "5555" + "4444"
        let result = Redactor().redact(input)
        #expect(result.hasPrefix("415-555-0005\n"))
        #expect(result.hasSuffix("[REDACTED:card]"))
        let digitsLeft = result.filter { $0.isNumber }
        #expect(!digitsLeft.contains(card.suffix(8)))
    }
}

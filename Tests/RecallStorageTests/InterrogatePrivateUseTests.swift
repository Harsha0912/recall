import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct InterrogatePrivateUseTests {
    // U+F8FF is the Apple logo, a private-use (Co) character. unicode61 treats Co as a
    // token character, so the index stores "\u{F8FF}pay" as one token.
    @Test func searchingTheExactStoredWordWithAPrivateUseCharacterFindsIt() throws {
        let store = try TempDatabase().open()
        try store.insert(makeMoment("Checkout with \u{F8FF}Pay today"))

        // Current code splits at U+F8FF and searches "pay", which is not a token in the index.
        #expect(try store.search("\u{F8FF}Pay").count == 1)
    }
}

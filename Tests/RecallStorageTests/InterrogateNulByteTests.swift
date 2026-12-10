import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct InterrogateNulByteTests {
    @Test func textAfterANulCharacterIsSavedAndSearchable() throws {
        let store = try TempDatabase().open()
        let moment = makeMoment("visible head\u{0}hidden tail pineapple", title: "a\u{0}b")
        try store.insert(moment)

        // Current code: bind_text(..., -1, ...) stops at the first NUL, so only "visible head" is stored.
        #expect(try store.search("pineapple").count == 1)
        #expect(try store.search("visible").first?.moment.text == moment.text)
    }
}

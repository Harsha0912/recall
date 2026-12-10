// Target: RecallKitTests
import Foundation
import RecallKit
import Testing

struct InterrogateSinceSignTests {
    /// Int() accepts a leading "+", so these pass the length checks and parse.
    @Test(arguments: ["+026-11-28", "2026-+1-05", "2026-11-+5", "2026-+1-+5"])
    func signedDatePartsAreRejected(_ text: String) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(SinceParser.date(from: text, calendar: utc) == nil)
    }
}

import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct InterrogateUpdateMissingRowTests {
    @Test func updatingAMomentThatIsNoLongerStoredDoesNotSilentlySucceed() throws {
        let store = try TempDatabase().open()
        var moment = makeMoment("reply begins", at: 5_000)
        try store.insert(moment)
        try store.deleteMoments(since: Date(timeIntervalSince1970: 4_000))

        moment.text = "reply begins and grows with mango"
        moment.updatedAt = Date(timeIntervalSince1970: 5_004)

        // Current code: UPDATE ... WHERE id = ? touches 0 rows and returns normally,
        // so CapturePipeline reports .updated while nothing is on disk.
        #expect(throws: (any Error).self) { try store.update(moment) }
    }
}

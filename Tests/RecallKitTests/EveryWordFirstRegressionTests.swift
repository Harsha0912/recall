import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private func speech(_ id: Int64, _ text: String) -> (SearchItem.Source, String) {
    let start = Date(timeIntervalSince1970: 1_800_000_000 + Double(id) * 600)
    return (
        .audio(
            TranscriptRecord(
                id: id,
                stream: .system,
                startedAt: start,
                endedAt: start.addingTimeInterval(1),
                text: text
            )
        ), text
    )
}

@Test func everyKeywordMatchComesBeforeAMatchByMeaningAlone() {
    var lists = ResultLists()
    lists.add([speech(1, "amber harbor"), speech(2, "harbor with amber")], foundBy: .keyword)
    lists.add([speech(3, "a quiet bay")], foundBy: .meaning)

    let found = lists.fused(limit: 3)

    #expect(found.map(\.text) == ["amber harbor", "harbor with amber", "a quiet bay"])
}

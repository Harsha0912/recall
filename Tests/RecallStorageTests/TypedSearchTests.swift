import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let noon = Date(timeIntervalSince1970: 1_800_000_000)

private func page(_ text: String, _ title: String, after seconds: Double) -> Moment {
    makeMoment(text, title: title, at: noon.timeIntervalSince1970 + seconds)
}

@Test func typingAWordRanksLikeTheWholeWord() throws {
    let store = try TempDatabase().openDatabase().moments
    for index in 0..<90 {
        let filler = String(repeating: "garden path ", count: index * 7 % 23)
        let hits = String(repeating: "budget ", count: 1 + index % 4)
        let text = filler + hits + filler
        try store.insert(page(text, "Page \(index)", after: Double(index * 31 % 90)))
    }

    for limit in [1, 7, 30, 60, 120] {
        let typed = try store.search("budg*", limit: limit)
        let whole = try store.search("budget", limit: limit)
        #expect(typed.map(\.moment) == whole.map(\.moment))
        #expect(typed.map(\.snippet) == whole.map(\.snippet))
        #expect(typed.count == min(limit, 90))
    }
}

@Test func equallyGoodMatchesComeNewestFirstWhereverTheListIsCut() throws {
    let store = try TempDatabase().openDatabase().moments
    let order = (0..<40).map { $0 * 17 % 40 }
    for second in order {
        try store.insert(page("budget plan", "Same", after: Double(second)))
    }

    for limit in [1, 5, 39, 40, 41] {
        let found = try store.search("budg*", limit: limit).map(\.moment.timestamp)
        let newest = (0..<40).reversed().prefix(limit).map { noon.addingTimeInterval(Double($0)) }
        #expect(found == Array(newest))
    }
}

@Test func matchesFromTheSameInstantKeepTheOrderTheyWereSavedIn() throws {
    let store = try TempDatabase().openDatabase().moments
    let saved = (0..<12).map { _ in page("budget plan", "Same", after: 0) }
    for moment in saved { try store.insert(moment) }

    #expect(try store.search("budg*", limit: 5).map(\.moment.id) == saved.prefix(5).map(\.id))
}

@Test(arguments: [-1, 0, 1])
func aLongRunOfEqualMatchesStillComesNewestFirst(extra: Int) throws {
    let store = try TempDatabase().openDatabase().moments
    let limit = 10
    let count = limit + MomentStore.mostTiesRead + extra
    try store.insert(page("budget budget budget", "Same", after: -1))
    for second in 0..<count {
        try store.insert(page("budget plan notes", "Same", after: Double(second)))
    }

    let found = try store.search("budg*", limit: limit).map(\.moment.timestamp)
    let newest = (0..<count).reversed().prefix(limit - 1).map {
        noon.addingTimeInterval(Double($0))
    }
    #expect(found == [noon.addingTimeInterval(-1)] + newest)
}

@Test func typingFindsNothingWhenAskedForNothing() throws {
    let store = try TempDatabase().openDatabase().moments
    try store.insert(page("budget plan", "Page", after: 0))

    #expect(try store.search("budg*", limit: 0).isEmpty)
    #expect(try store.search("zebr*", limit: 10).isEmpty)
}

@Test func savingStillWorksAfterASearchThatStoppedEarly() throws {
    let database = try TempDatabase().openDatabase()
    for second in 0..<50 {
        let text = String(repeating: "budget ", count: 1 + second)
        try database.moments.insert(page(text, "Page", after: Double(second)))
    }

    #expect(try database.moments.search("budg*", limit: 3).count == 3)
    try database.moments.insert(page("budgie", "Bird", after: 60))
    #expect(try database.moments.search("budgi*", limit: 3).map(\.moment.text) == ["budgie"])
}

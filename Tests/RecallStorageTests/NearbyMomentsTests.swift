import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = 1_800_000_000.0

private func moment(_ index: Int, app: String, at offset: Double, lasting: Double?) -> Moment {
    var moment = makeMoment("moment \(index)", app: app, at: start + offset)
    moment.updatedAt = lasting.map { moment.timestamp.addingTimeInterval($0) }
    return moment
}

private func fill(_ database: RecallDatabase, count: Int, longest: Double) throws {
    var random = SeededGenerator(seed: 7)
    for index in 0..<count {
        let lasting: Double? =
            index == count / 3
            ? longest
            : Bool.random(using: &random) ? Double.random(in: 0...50, using: &random) : nil
        try database.moments.insert(
            moment(index, app: "App \(index % 7)", at: Double(index) * 30, lasting: lasting)
        )
    }
}

private func expectSameAnswers(
    _ database: RecallDatabase,
    as plain: RecallDatabase,
    count: Int
) throws {
    for offset in stride(from: -100.0, to: Double(count) * 30 + 200, by: 95) {
        let from = Date(timeIntervalSince1970: start + offset)
        let to = from.addingTimeInterval(120)
        for newestFirst in [false, true] {
            for limit in [nil, 6] {
                let found = try database.moments.moments(
                    from: from,
                    to: to,
                    limit: limit,
                    newestFirst: newestFirst
                )
                let expected = try plain.moments.moments(
                    from: from,
                    to: to,
                    limit: limit,
                    newestFirst: newestFirst
                )
                #expect(found == expected)
            }
        }
    }
}

@Test func momentsNearATimeAreTheSameOnceTheLongestOneIsKnown() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 120, longest: 1_500)
    _ = try database.moments.appNames(limit: 10)
    let plain = try temp.openDatabase()
    let version = try database.database.otherConnectionsVersion()
    #expect(database.database.momentSpan.longest(version: version) == 1_500)
    #expect(plain.database.momentSpan.longest(version: 0) == nil)
    try expectSameAnswers(database, as: plain, count: 120)
}

@Test func aMomentThatGrowsLongerLaterIsStillFound() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60, longest: 40)
    _ = try database.moments.appNames(limit: 10)
    var early = moment(900, app: "Early", at: 45, lasting: nil)
    try database.moments.insert(early)
    early.updatedAt = Date(timeIntervalSince1970: start + 1_700)
    try database.moments.update(early)
    let near = Date(timeIntervalSince1970: start + 1_690)
    let found = try database.moments.moments(from: near, to: near.addingTimeInterval(5))
    #expect(found.contains { $0.id == early.id })
    try expectSameAnswers(database, as: try temp.openDatabase(), count: 60)
}

@Test func aLongerMomentSavedByAnotherProcessIsStillFound() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60, longest: 40)
    _ = try database.moments.appNames(limit: 10)
    let other = try temp.openDatabase()
    let long = moment(901, app: "Other", at: 10, lasting: 1_600)
    try other.moments.insert(long)
    let near = Date(timeIntervalSince1970: start + 1_600)
    let found = try database.moments.moments(from: near, to: near.addingTimeInterval(5))
    #expect(found.contains { $0.id == long.id })
}

@Test func aLongerMomentSavedJustBeforeTheReadIsStillFound() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60, longest: 40)
    _ = try database.moments.appNames(limit: 10)
    let other = try temp.openDatabase()
    let long = moment(909, app: "Between", at: 10, lasting: 1_600)
    let near = Date(timeIntervalSince1970: start + 1_600)
    let found = try database.moments.moments(from: near, to: near.addingTimeInterval(5)) {
        try other.moments.insert(long)
    }
    #expect(found.contains { $0.id == long.id })
}

@Test func aLongerMomentSavedWhileTheListsLoadIsStillFound() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60, longest: 40)
    let long = moment(902, app: "During", at: 10, lasting: 1_600)
    var saved = false
    let names = try database.moments.appNames(limit: 10, rowsPerPage: 8) {
        guard !saved else { return }
        saved = true
        try database.moments.insert(long)
    }
    #expect(names.contains("During"))
    let near = Date(timeIntervalSince1970: start + 1_600)
    let found = try database.moments.moments(from: near, to: near.addingTimeInterval(5))
    #expect(found.contains { $0.id == long.id })
}

@Test(arguments: [1, 7, 60, 4_096])
func appNamesReadInPagesComeNewestFirst(rowsPerPage: Int) throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    #expect(try database.moments.appNames(limit: 5, rowsPerPage: rowsPerPage) {}.isEmpty)
    try fill(database, count: 60, longest: 40)
    try database.moments.insert(moment(903, app: "", at: 9_000, lasting: nil))
    try database.moments.insert(moment(904, app: "Oldest", at: -9_000, lasting: nil))
    let expected = (53..<60).reversed().map { "App \($0 % 7)" } + ["Oldest"]
    var pauses = 0
    let names = try database.moments.appNames(limit: 100, rowsPerPage: rowsPerPage) { pauses += 1 }
    #expect(names == expected)
    #expect(pauses == (62 + rowsPerPage - 1) / rowsPerPage)
    #expect(
        try database.moments.appNames(limit: 3, rowsPerPage: rowsPerPage) {}
            == Array(expected.prefix(3))
    )
}

@Test func speakerNamesComeNewestFirstWithoutBlanks() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    for (index, speaker) in ["Ana", nil, "Ben", "", "Ana", "Cy"].enumerated() {
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start + Double(index)),
                endedAt: Date(timeIntervalSince1970: start + Double(index) + 1),
                speaker: speaker,
                text: "words"
            )
        )
    }
    #expect(try database.transcripts.speakerNames(limit: 10) == ["Cy", "Ana", "Ben"])
    #expect(try database.transcripts.speakerNames(limit: 1) == ["Cy"])
}

@Test func openingTheListAgainReadsOnlyWhatIsNew() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60, longest: 40)
    func names(expecting pages: Int) throws -> [String] {
        var pauses = 0
        let names = try database.moments.appNames(limit: 100, rowsPerPage: 10) { pauses += 1 }
        #expect(pauses == pages)
        #expect(try names == temp.openDatabase().moments.appNames(limit: 100))
        return names
    }
    let first = try names(expecting: 6)
    #expect(try names(expecting: 0) == first)
    try database.moments.insert(moment(905, app: "New", at: 90_000, lasting: nil))
    #expect(try names(expecting: 1) == ["New"] + first)
    try temp.openDatabase().moments.insert(moment(906, app: "Outside", at: 91_000, lasting: nil))
    #expect(try names(expecting: 7) == ["Outside", "New"] + first)
}

@Test func aDeletedAppLeavesTheListEvenWhenItsRowNumberIsUsedAgain() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 20, longest: 40)
    try database.moments.insert(moment(907, app: "Secret", at: 90_000, lasting: nil))
    #expect(try database.moments.appNames(limit: 1) == ["Secret"])
    _ = try database.moments.deleteMoments(since: Date(timeIntervalSince1970: start + 89_000))
    try database.moments.insert(moment(908, app: "Later", at: 95_000, lasting: nil))
    let names = try database.moments.appNames(limit: 100)
    #expect(names.first == "Later")
    #expect(!names.contains("Secret"))
}

@Test(arguments: [false, true])
func aHiddenAppNeverSharesTheRememberedList(hiddenFirst: Bool) throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    func vault(_ index: Int, at offset: Double) -> Moment {
        var secret = moment(index, app: "Vault", at: offset, lasting: nil)
        secret.bundleID = "com.example.vault"
        return secret
    }
    try database.moments.insert(moment(1, app: "Notes", at: 0, lasting: nil))
    try database.moments.insert(vault(2, at: 60))
    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
    let everything = ["Vault", "Notes"]
    for round in 0..<4 {
        if (round % 2 == 0) == hiddenFirst {
            #expect(try shared.moments.appNames(limit: 10) == ["Notes"])
        } else {
            #expect(try database.moments.appNames(limit: 10) == everything)
        }
    }
    try database.moments.insert(vault(3, at: 80))
    #expect(try shared.moments.appNames(limit: 10) == ["Notes"])
    #expect(try database.moments.appNames(limit: 10) == everything)
}

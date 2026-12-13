import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct TempDatabase {
    let url: URL
    let keyStore: InMemoryKeyStore

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("recall.db")
        keyStore = InMemoryKeyStore()
    }

    func open() throws -> MomentStore {
        try MomentStore(databaseURL: url, keyStore: keyStore)
    }

    func openDatabase() throws -> RecallDatabase {
        try RecallDatabase(databaseURL: url, keyStore: keyStore)
    }
}

func makeMoment(
    _ text: String,
    app: String = "Notes",
    bundleID: String = "com.apple.Notes",
    title: String = "Untitled",
    url: String? = nil,
    at seconds: TimeInterval = 1_800_000_000
) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: seconds),
        appName: app,
        bundleID: bundleID,
        windowTitle: title,
        url: url,
        text: text,
        source: .accessibility
    )
}

@Test func insertedMomentComesBackFromSearch() throws {
    let store = try TempDatabase().open()
    let moment = makeMoment("Lunch with Anjali about the recall project", url: "https://a.com")

    try store.insert(moment)
    let hits = try store.search("anjali")

    #expect(hits.count == 1)
    #expect(hits.first?.moment == moment)
    #expect(try store.count() == 1)
}

@Test func snippetHighlightsTheMatchingWord() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("The quarterly budget review is on Friday"))

    let snippet = try #require(try store.search("budget").first?.snippet)

    #expect(snippet.contains("**budget**"))
    #expect(snippet.contains("quarterly"))
}

@Test func searchAlsoMatchesWindowTitleAppNameAndURL() throws {
    let store = try TempDatabase().open()
    try store.insert(
        makeMoment("hello", app: "Safari", title: "Invoice draft", url: "https://github.com/x")
    )

    #expect(try store.search("invoice").count == 1)
    #expect(try store.search("safari").count == 1)
    #expect(try store.search("github").count == 1)
}

@Test func filtersByAppAndTime() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("standup notes", app: "Notes", at: 1_000))
    try store.insert(
        makeMoment("standup notes", app: "Slack", bundleID: "com.tinyspeck", at: 2_000)
    )
    try store.insert(makeMoment("standup notes", app: "Notes", at: 3_000))

    #expect(try store.search("standup", app: "slack").count == 1)
    #expect(try store.search("standup", app: "com.tinyspeck").count == 1)
    #expect(try store.search("standup", since: Date(timeIntervalSince1970: 2_000)).count == 2)
    #expect(try store.search("standup", until: Date(timeIntervalSince1970: 2_000)).count == 1)
    #expect(try store.search("standup", limit: 1).count == 1)
}

@Test func equalMatchesComeBackNewestFirst() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("deploy finished", at: 1_000))
    try store.insert(makeMoment("deploy finished", at: 3_000))
    try store.insert(makeMoment("deploy finished", at: 2_000))

    let times = try store.search("deploy").map(\.moment.timestamp.timeIntervalSince1970)

    #expect(times == [3_000, 2_000, 1_000])
}

@Test func betterMatchesRankFirst() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("rust rust rust compiler notes", at: 1_000))
    try store.insert(makeMoment("a long page that mentions rust once among many words", at: 2_000))

    let first = try #require(try store.search("rust").first)

    #expect(first.moment.timestamp.timeIntervalSince1970 == 1_000)
}

@Test(arguments: [
    "C++ (draft)", "\"unbalanced", "NEAR(", "title:secret", "a AND OR NOT", "-", "***", "",
])
func punctuationInQueriesNeverBreaksSearch(query: String) throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("C++ draft title secret notes"))

    _ = try store.search(query)
}

@Test func prefixSearchWithStar() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("meeting moved to Tuesday"))

    #expect(try store.search("meet*").count == 1)
    #expect(try store.search("meet").isEmpty)
}

@Test func searchQueryQuotesEveryWord() {
    #expect(SearchQuery.ftsQuery(from: "C++ (draft) meet*") == "\"C\" \"draft\" \"meet\"*")
    #expect(SearchQuery.ftsQuery(from: " -- ") == nil)
}

@Test func searchQueryKeepsPunctuatedWordsTogetherAsAPhrase() {
    #expect(SearchQuery.ftsQuery(from: "github.com") == "\"github com\"")
    #expect(SearchQuery.ftsQuery(from: "e-mail draft*") == "\"e mail\" \"draft\"*")
    #expect(SearchQuery.ftsQuery(from: "\"github.com\"*") == "\"github com\"*")
}

@Test(arguments: ["github.com", "don't", "e-mail", "REDACTED:card", "4242-4242", "git*"])
func searchFindsWordsWithPunctuationInside(query: String) throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("github.com don't e-mail 4242-4242 [REDACTED:card]"))

    #expect(try store.search(query).count == 1)
}

@Test func deleteRemovesRecentMomentsFromTableAndIndex() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("old secret plan", at: 1_000))
    try store.insert(makeMoment("new secret plan", at: 5_000))

    let deleted = try store.deleteMoments(since: Date(timeIntervalSince1970: 4_000))

    #expect(deleted == 1)
    #expect(try store.count() == 1)
    #expect(try store.search("new").isEmpty)
    #expect(try store.search("old").count == 1)
}

@Test func reopeningWithTheSameKeyKeepsTheData() throws {
    let database = try TempDatabase()
    try database.open().insert(makeMoment("remember the milk"))

    let reopened = try database.open()

    #expect(try reopened.search("milk").count == 1)
}

@Test func reopeningWithAWrongKeyFails() throws {
    let database = try TempDatabase()
    try database.open().insert(makeMoment("remember the milk"))

    let wrongKeys = InMemoryKeyStore(key: DatabaseKey.random())
    #expect(throws: StorageError.wrongKey) {
        try MomentStore(databaseURL: database.url, keyStore: wrongKeys)
    }
    #expect(try database.open().search("milk").count == 1)
}

@Test func missingKeyForExistingDatabaseIsAnErrorAndMakesNoNewKey() throws {
    let database = try TempDatabase()
    try database.open().insert(makeMoment("remember the milk"))

    let emptyKeyStore = InMemoryKeyStore()
    #expect(throws: StorageError.keyMissingForExistingDatabase(path: database.url.path)) {
        try MomentStore(databaseURL: database.url, keyStore: emptyKeyStore)
    }
    #expect(try emptyKeyStore.readKey() == nil)
}

@Test func emptyLeftoverFileStillGetsANewKey() throws {
    let database = try TempDatabase()
    FileManager.default.createFile(atPath: database.url.path, contents: nil)

    let store = try database.open()

    #expect(try store.count() == 0)
    #expect(try database.keyStore.readKey() != nil)
}

@Test func databaseFileIsEncryptedAtRest() throws {
    let database = try TempDatabase()
    do {
        let store = try database.open()
        for index in 0..<50 {
            try store.insert(makeMoment("zebrapineapple plaintext marker \(index)"))
        }
    }

    for suffix in ["", "-wal"] {
        let path = database.url.path + suffix
        guard let bytes = FileManager.default.contents(atPath: path) else { continue }
        #expect(bytes.range(of: Data("SQLite format 3".utf8)) == nil)
        #expect(bytes.range(of: Data("zebrapineapple".utf8)) == nil)
    }
    let mainFile = try #require(FileManager.default.contents(atPath: database.url.path))
    #expect(mainFile.count > 4096)
}

@Test func updateReplacesTextKeepsStartTimeAndKeepsSearchInSync() throws {
    let store = try TempDatabase().open()
    var moment = makeMoment("The reply begins", at: 1_000)
    try store.insert(moment)

    moment.text = "The reply begins and then finishes with pineapple"
    moment.updatedAt = Date(timeIntervalSince1970: 1_004)
    try store.update(moment)

    #expect(try store.count() == 1)
    let hit = try #require(try store.search("pineapple").first)
    #expect(hit.moment == moment)
    #expect(hit.moment.timestamp.timeIntervalSince1970 == 1_000)
    #expect(try store.search("begins").count == 1)
}

@Test func updateWithSameTextOnlyMovesTheEndTimeAndKeepsSearch() throws {
    let store = try TempDatabase().open()
    var moment = makeMoment("same pineapple text", at: 1_000)
    try store.insert(moment)

    moment.updatedAt = Date(timeIntervalSince1970: 1_004)
    try store.update(moment)

    let hit = try #require(try store.search("pineapple").first)
    #expect(hit.moment == moment)
    #expect(try store.search("pineapple").count == 1)
}

@Test func textAfterANulCharacterIsSavedAndSearchable() throws {
    let store = try TempDatabase().open()
    let moment = makeMoment("visible head\u{0}hidden tail pineapple", title: "a\u{0}b")
    try store.insert(moment)

    #expect(try store.search("pineapple").count == 1)
    #expect(try store.search("visible").first?.moment == moment)
}

@Test func newestMomentsComeNewestFirstAndStopAtTheStart() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("old", app: "Mail", at: 1_000))
    try store.insert(makeMoment("middle", app: "Notes", at: 2_000))
    try store.insert(makeMoment("new", app: "Safari", at: 3_000))

    let newest = try store.newestMoments(since: Date(timeIntervalSince1970: 1_500), limit: 5)

    #expect(newest.map(\.appName) == ["Safari", "Notes"])
}

@Test func prefixSearchFiltersAndRanksBeforeLimitingHighlights() throws {
    let folder = try makeTemporaryFolder("prefix-order")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let first = makeMoment("project plan", at: 2_000)
    let tied = makeMoment("project plan", at: 2_000)
    let strongest = makeMoment("project project", at: 1_000)
    let mail = makeMoment("project project", app: "Mail", at: 2_500)
    let latest = makeMoment("project project", at: 3_000)
    for moment in [
        makeMoment("project plan", at: 1_500), first, tied, strongest,
        mail, latest,
    ] {
        try store.insert(moment)
    }

    let unfiltered = try store.search("proj*", limit: 5)
    #expect(unfiltered.map(\.moment) == [latest, mail, strongest, first, tied])
    #expect(unfiltered.first?.snippet == "**project** **project**")

    let hits = try store.search(
        "proj*",
        limit: 3,
        app: "notes",
        since: Date(timeIntervalSince1970: 1_000),
        until: Date(timeIntervalSince1970: 3_000)
    )

    #expect(hits.map(\.moment) == [strongest, first, tied])
    #expect(hits.map(\.snippet) == unfiltered.suffix(3).map(\.snippet))
}

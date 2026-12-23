import Foundation
import RecallCore
import RecallEmbeddings
import RecallProcessTestSupport
import RecallScreen
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private let otherWork = "quarterly travel budget spreadsheet with hotel and train totals"

@Test func speechThatIsCloserInMeaningComesBeforeAnUnrelatedScreen() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.addMoment("the harbor office keeps a list of unrelated errands")
    try fixture.addTranscript("the amber lantern hangs above the harbor gate")
    try await fixture.indexEverything()

    let response = try await fixture.service().search(
        SearchRequest(query: "amber lantern above harbor gate", mode: .meaning)
    )

    #expect(response.items.first?.text == "the amber lantern hangs above the harbor gate")
    #expect(response.items.count == 2)
}

@Test func aMistypedWordStillFindsTheMomentWithTheOtherWords() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let wanted = "The Porto venue only holds eighty people"
    try fixture.addTranscript(wanted)
    for minute in 1...8 { try fixture.addMoment("\(otherWork) \(minute)", minutes: Double(minute)) }
    try await fixture.indexEverything()
    let service = fixture.service()

    let hybrid = try await service.search(SearchRequest(query: "Porto vennue eighty"))
    let keyword = try await service.search(
        SearchRequest(query: "Porto vennue eighty", mode: .keyword)
    )

    #expect(hybrid.items.first?.text == wanted)
    #expect(hybrid.items.first?.foundBy == [.meaning])
    #expect(keyword.items.isEmpty)
}

@Test func aMomentWithEveryWordComesBeforeOnesWithSomeOfThem() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let filler = (1...30).map { "paragraph \($0) of a long page about something else" }
    let complete = (filler + ["copper kettle"] + filler).joined(separator: "\n")
    try fixture.addMoment(complete, title: "Long page")
    for minute in 1...12 {
        try fixture.addMoment("copper copper pipe \(minute)", minutes: Double(minute))
    }
    try await fixture.indexEverything()

    let response = try await fixture.service().search(SearchRequest(query: "copper kettle"))

    #expect(response.items.first?.text == complete)
    #expect(response.items.count > 1)
}

@Test func repeatsOfTheSameLinesMoveBelowOtherMomentsAndStayListed() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    for minute in 0..<6 {
        try fixture.addMoment(
            "Invoice export plan\nLast updated \(minute) minutes ago",
            title: "Plan",
            minutes: Double(minute)
        )
    }
    let changed = "Invoice export plan: cancelled\nLast updated today by somebody on the team"
    try fixture.addMoment(changed, title: "Plan", minutes: 7)
    let elsewhere = "Notes from the call with a longer line about the invoice for the export team"
    try fixture.addMoment(elsewhere, title: "Call", minutes: 8)

    let response = try await fixture.service(useFake: false).search(
        SearchRequest(query: "invoice export", mode: .keyword)
    )

    #expect(response.items.count == 8)
    #expect(Set(response.items.prefix(3).map(\.text)).isSuperset(of: [changed, elsewhere]))
}

@Test func aDeeperSearchAlwaysReadsMoreRows() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    for minute in 0..<400 {
        try fixture.addTranscript("lantern number \(minute)", minutes: Double(minute))
    }
    let service = fixture.service(useFake: false)
    for limit in [1, 2, 5, 20, 40, 60] {
        let smaller = SearchService.candidates(for: SearchRequest(query: "lantern", limit: limit))
        let larger = SearchService.candidates(
            for: SearchRequest(query: "lantern", limit: limit + 1)
        )
        #expect(smaller < larger && smaller >= limit * SearchService.candidateFactor)
        let response = try await service.search(
            SearchRequest(query: "lantern", mode: .keyword, limit: limit)
        )
        #expect(response.items.count == limit)
    }
}

@Test func someOfTheWordsAloneKeepsTheWeakMatchNote() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.addMoment((1...40).map { "topic\($0)" }.joined(separator: " ") + " lantern")
    let engine = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })

    let response = try await fixture.service(engine: engine).search(
        SearchRequest(query: "lantern zxqvbn")
    )

    #expect(response.items.count == 1)
    #expect(response.note == SearchService.weakMatchNote)
}

@Test func partialMatchesKeepHiddenAppsAndFiltersOut() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.addMoment("amber lantern receipt", app: "Diary")
    try fixture.addMoment("amber lantern drawing", app: "Notes", minutes: 60)
    try await fixture.indexEverything()
    let shared = SearchService(
        database: fixture.database.hiding(ShareFilter(bundleIDs: ["com.example.diary"])),
        engine: fixture.engine
    )

    let hidden = try await shared.search(SearchRequest(query: "amber lantern zxqvbn"))
    let filtered = try await fixture.service().search(
        SearchRequest(
            query: "amber lantern zxqvbn",
            until: MeaningFixture.start.addingTimeInterval(1_800)
        )
    )

    #expect(hidden.items.map(\.text) == ["amber lantern drawing"])
    #expect(filtered.items.map(\.text) == ["amber lantern receipt"])
}

private func spoken(_ text: String, id: Int64) -> SearchItem.Source {
    .audio(
        TranscriptRecord(
            id: id,
            stream: .mic,
            startedAt: MeaningFixture.start,
            endedAt: MeaningFixture.start.addingTimeInterval(1),
            text: text
        )
    )
}

@Test func aGoodMatchBeyondThePageCannotRemoveTheWarning() {
    let weak = spoken("nearly every word but far in meaning", id: 1)
    let good = spoken("close in meaning", id: 2)
    var lists = ResultLists()
    lists.markWeak(weak)
    lists.add([(weak, ""), (good, "")], foundBy: .meaning)

    #expect(lists.onlyWeakMatches(lists.fused(limit: 1)))
    #expect(!lists.onlyWeakMatches(lists.fused(limit: 2)))
}

private let sharedWords: [(query: String, text: String, share: Double)] = [
    ("porto venue eighty", "The Porto venue only holds eighty people", 1.0),
    ("Porto vennue eighty", "The Porto venue only holds eighty people", 0.6667),
    ("what was that about invoices", "One invoice was late", 1.0),
    ("what makes the humming noise", "The amplifier makes a buzz", 0.0),
    ("error RQ-4821", "An error with rq 4821 today", 1.0),
    ("error RQ-4821", "An error with rq 77 and 4821", 0.0),
    ("late error RQ-4821", "An error with RQ-4821 again", 0.6667),
    ("late error RQ-4821", "An error with rq 77-4821, late", 0.6667),
    ("naïve plan straße", "Ein NAÏVER plan — Straße", 1.0),
    ("CAFÉ", "the cafe is open", 1.0),
    ("bus", "a busy street", 0.0),
    ("what was that about", "what was that about", 0.0),
    ("", "anything", 0.0),
]

@Test(arguments: sharedWords)
func theBonusFollowsTheShareOfWords(query: String, text: String, share: Double) {
    let bonus = WordShare(query).bonus(for: spoken(text, id: 1))
    let expected = WordShare.bonus * Float(share * share * share)
    #expect(abs(bonus - expected) < 0.001)
}

@Test func aCloseRoughIdeaStaysAboveAPageThatSharesOneWord() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let wanted = "amplifier hum starts with the kitchen fridge"
    try fixture.addMoment(wanted, title: "Band")
    let long = (1...20).map { "manual section \($0) about garden furniture and noise" }
    try fixture.addMoment(long.joined(separator: "\n"), title: "Manual", minutes: 60)
    try await fixture.indexEverything()

    let response = try await fixture.service().search(
        SearchRequest(query: "noise hum starts kitchen zxqvbn")
    )

    #expect(response.items.first?.text == wanted)
}

@Test(arguments: [
    (Float(0.70), [1, 11, 2, 12, 3] as [Int64]),
    (Float(0.72), [1, 11, 2, 12, 3] as [Int64]),
    (Float(0.74), [11, 1, 12, 2, 3] as [Int64]),
])
func speechGoesFirstOnlyWhenItIsClearlyCloser(similarity: Float, expected: [Int64]) {
    func found(_ id: Int64, _ similarity: Float) -> SearchService.Found {
        (similarity, spoken("remark", id: id))
    }
    let order = SearchService.alternating(
        [found(1, 0.7), found(2, 0.6), found(3, 0.5)],
        [found(11, similarity), found(12, 0.5)]
    )
    let ids = order.map { match -> Int64? in
        guard case .audio(let record) = match.source else { return nil }
        return record.id
    }
    #expect(ids == expected)
}

@Test(arguments: [
    (["fox plot", "feeding twelve"], 1.0),
    (["fox", "", "feeding plot twelve"], 1.0),
    (["fox parcel", "scale grams", "feeding queue", "shed key", "plot twelve"], 0.5),
    (["nothing here"], 0.0),
])
func scatteredWordsOnAScreenDoNotAddUp(lines: [String], share: Double) {
    let moment = Moment(
        timestamp: MeaningFixture.start,
        appName: "Mail",
        bundleID: "test.mail",
        windowTitle: "Inbox",
        text: lines.joined(separator: "\n"),
        source: .accessibility
    )
    let bonus = WordShare("fox feeding plot twelve").bonus(for: .screen(moment))
    #expect(abs(bonus - WordShare.bonus * Float(share * share * share)) < 0.001)
}

private func plainShare(_ words: [String], of lines: [String], beside heading: String) -> Double {
    func found(_ text: String) -> Set<String> {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: nil
        )
        let parts = folded.split { !$0.isLetter && !$0.isNumber }
        return Set(words.filter { word in parts.contains { $0.hasPrefix(word) } })
    }
    let title = found(heading)
    let marks = lines.filter { $0.contains { !$0.isWhitespace } }.map(found)
    let best = marks.indices.map { index in
        title.union(marks[index]).union(index > 0 ? marks[index - 1] : []).count
    }
    return Double(max(title.count, best.max() ?? 0)) / Double(words.count)
}

@Test func theBonusAgreesWithAPlainReadingOfTheText() {
    var dice = SystemRandomNumberGenerator()
    let words = ["amber", "lantern", "harbor", "kettle"]
    let pieces =
        words.map { $0.uppercased() } + words + [
            "Ámber", "lanterns", "xharbor", "kett", "kettle-harbor", "—", "…", "•amber", "漢字",
            "42", "  ", "\t", "don’t", "🙂", "é", "ß", "harbor.",
        ]
    let breaks = ["\n", "\r\n", "\n\n", "\n \n", "\u{2028}", "\u{85}"]
    for _ in 0..<2_000 {
        var text = ""
        for _ in 0..<Int.random(in: 0...24, using: &dice) {
            text += pieces.randomElement(using: &dice)!
            let endsLine = Int.random(in: 0..<4, using: &dice) == 0
            text += endsLine ? breaks.randomElement(using: &dice)! : " "
        }
        let title = pieces.randomElement(using: &dice)!
        let moment = Moment(
            timestamp: MeaningFixture.start,
            appName: "Mail",
            bundleID: "test.mail",
            windowTitle: title,
            text: text,
            source: .accessibility
        )
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let share = plainShare(words, of: lines.map(String.init), beside: title + " Mail")
        let expected = share * 4 < 2 ? 0 : WordShare.bonus * Float(share * share * share)
        let bonus = WordShare(words.joined(separator: " ")).bonus(for: .screen(moment))
        #expect(abs(bonus - expected) < 0.001, "\(title) | \(text.debugDescription)")
    }
}

@Test func resultsFoundByMeaningStillShowTheirSnippet() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.addMoment("the harbor gate opens late", title: "Gate")
    try fixture.addTranscript("the amber lantern hangs above the gate")
    try await fixture.indexEverything()

    for mode in [SearchMode.hybrid, .meaning] {
        let response = try await fixture.service().search(
            SearchRequest(query: "gate lantern zxqvbn", mode: mode)
        )
        #expect(response.items.count == 2)
        #expect(response.items.allSatisfy { $0.snippet == $0.text })
    }
}

@Test func linesWithTheWordsAreFoundInAnyAlphabet() {
    let text = "Café open\r\n  Plan B \nnothing\u{2028}ПЛАН готов\nreplanned"
    #expect(TextBytes.lines(in: text, containing: ["plan"]) == ["plan b", "replanned"])
    #expect(
        TextBytes.lines(in: text, containing: ["план", "café"]) == ["план готов", "café open"]
    )
    #expect(TextBytes.lines(in: "One\n TWO words ", containing: ["two"]) == ["two words"])
    #expect(TextBytes.lines(in: "", containing: ["two"]).isEmpty)
}

private func recordRecallWindow(showing shown: Moment, in fixture: MeaningFixture) async throws {
    let folder = fixture.folder
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: fixture.database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: DatabaseKey.random(),
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let windows = OwnWindows()
    let recorder = OwnWindowRecorder(
        context: context,
        windows: windows,
        isAway: { false },
        timing: OwnWindowRecorder.Timing(settle: 0.02, tick: 0.05),
        now: { MeaningFixture.start.addingTimeInterval(3_600) }
    )
    try await recorder.start()
    var state = RecordingState(paused: false)
    state.ownWindows = .always
    await recorder.apply(state)
    try recorder.show(
        OwnWindowView(
            windowID: 9,
            title: "Quick Search",
            text: shown.text,
            moments: [shown],
            spans: [],
            frames: []
        )
    )
    do {
        try await waitUntil("the Recall window to be recorded") { windows.isApproved(9) }
    } catch {
        await recorder.stop()
        throw error
    }
    await recorder.stop()
}

@Test func recordedRecallWindowsStayOutOfSearchUnlessRecallIsChosen() async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let shown = try fixture.addMoment("The Porto venue only holds eighty people", title: "Plan")
    try await recordRecallWindow(showing: shown, in: fixture)
    try await fixture.indexEverything()
    let searches: [(query: String, mode: SearchMode)] = [
        ("Porto eighty", .keyword), ("Porto eighty", .hybrid),
        ("Porto vennue eighty", .hybrid), ("Porto venue eighty", .meaning),
    ]

    for (query, mode) in searches {
        let all = try await fixture.service().search(SearchRequest(query: query, mode: mode))
        let chosen = try await fixture.service().search(
            SearchRequest(query: query, mode: mode, app: "Recall")
        )
        #expect(all.items.map(\.source) == [.screen(shown)], "\(query), \(mode)")
        #expect(chosen.items.map(\.text) == [shown.text], "\(query), \(mode)")
        #expect(chosen.items.allSatisfy { $0.source != .screen(shown) }, "\(query), \(mode)")
    }
}

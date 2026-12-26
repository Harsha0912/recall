import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private func openedLatest(_ fixture: PanelSearchFixture) async -> SearchPanelModel {
    let model = SearchPanelModel()
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: fixture.search)
    await model.refresh(model.request, using: fixture.search)
    return model
}

@MainActor
private final class PageReads {
    var count = 0
}

@discardableResult
private func spoke(
    _ fixture: PanelSearchFixture,
    at offset: TimeInterval,
    speaker: String? = nil,
    text: String? = nil
) throws -> TranscriptRecord {
    try fixture.context.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: fixture.start.addingTimeInterval(offset),
            endedAt: fixture.start.addingTimeInterval(offset + 4),
            speaker: speaker,
            text: text ?? "Garden words \(Int(offset))"
        )
    )
}

private func listed(_ source: SearchItem.Source, _ snippet: String) -> SearchItem {
    SearchItem(source: source, snippet: snippet, score: 0, foundBy: [])
}

@MainActor @Test func latestKeepsAMarkedRowThatANewerRepeatFoldsAway() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let repeated = "We should plant the early tomatoes today"
    try spoke(fixture, at: 0)
    let marked = try spoke(fixture, at: 10, text: repeated)
    try spoke(fixture, at: 20)
    let model = await openedLatest(fixture)
    try #require(model.items.count == 3)
    model.marks.toggle(at: 1)
    try spoke(fixture, at: 30, text: repeated)
    try spoke(fixture, at: 40)

    await model.renewLatest(using: fixture.search)
    model.requestLatest()
    await model.showLatest(using: fixture.search)

    let times = model.items.map { $0.time.timeIntervalSince(fixture.start) }
    #expect(times == [40, 30, 20, 10, 0])
    let row = try #require(model.items.firstIndex { $0.rowKey == .audio(marked.id) })
    #expect(model.marks.isMarked(row))
    #expect(model.marks.selection.count == 1)
    #expect(model.marks.withdrawn == 0)
}

@Test func latestDropsARowSinceGivenToAnotherSpeaker() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    var record = try spoke(fixture, at: 0, speaker: "Speaker 1")
    let row = listed(.audio(record), record.text)
    var request = SearchRequest(query: "")
    request.speaker = "speaker 1"
    let before = try await fixture.search.stillShown([row], with: [row], for: request)
    #expect(before.shown.count == 1 && before.rows.count == 1)

    record.speaker = "Speaker 2"
    #expect(try fixture.context.database.transcripts.updateSpeakers(of: [record]) == 1)
    let after = try await fixture.search.stillShown([row], with: [row], for: request)

    #expect(after.shown.isEmpty)
    #expect(after.rows.isEmpty)
}

@Test func latestTakesTheStoredWordsOfARowThatChanged() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let spoken = try spoke(fixture, at: 0, text: "Corrected garden words")
    var earlierSpeech = spoken
    earlierSpeech.text = "Misheard garden words"
    let moment = Moment(
        timestamp: fixture.start.addingTimeInterval(10),
        appName: "Notes",
        bundleID: "test.notes",
        windowTitle: "Garden",
        text: "Current garden list",
        source: .accessibility
    )
    try fixture.context.database.moments.insert(moment)
    var earlierScreen = moment
    earlierScreen.text = "Older garden list"

    let checked = try await fixture.search.stillShown(
        [
            listed(.screen(earlierScreen), earlierScreen.text),
            listed(.audio(earlierSpeech), earlierSpeech.text),
        ],
        with: [],
        for: SearchRequest(query: "")
    )

    #expect(checked.shown.map(\.snippet) == ["Current garden list", "Corrected garden words"])
    #expect(checked.shown.map(\.text) == ["Current garden list", "Corrected garden words"])
}

@MainActor @Test func latestReadsAPutOffPageOnlyOnce() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<8 { try spoke(fixture, at: Double(index) * 10) }
    let model = await openedLatest(fixture)
    model.marks.viewport = 0
    model.marks.viewportHeight = SearchRowLayout().frame(3, width: 0).maxY
    model.move(3)
    let before = model.items.map(\.rowKey)
    try spoke(fixture, at: 500)

    let reads = PageReads()
    for _ in 0..<5 {
        await model.renewLatest(using: fixture.search) {
            reads.count += 1
            return true
        }
    }

    #expect(reads.count == 1)
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.selection == 3)
}

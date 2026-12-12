import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let model = "test-model"
private let later = Date(timeIntervalSince1970: 1_900_000_000)
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func indexedDatabase(moments: Int, transcripts: Int = 0) throws -> RecallDatabase {
    let database = try TempDatabase().openDatabase()
    for offset in 0..<moments {
        let seconds = 1_800_000_000 + Double(offset)
        try database.moments.insert(makeMoment("moment \(offset)", at: seconds))
    }
    for offset in 0..<transcripts {
        try addTranscript("said \(offset)", to: database, at: Double(offset))
    }
    try indexEverything(in: database)
    return database
}

@discardableResult
private func addTranscript(_ text: String, to database: RecallDatabase, at seconds: Double)
    throws -> TranscriptRecord
{
    let begin = start.addingTimeInterval(seconds)
    return try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: begin,
            endedAt: begin.addingTimeInterval(1),
            speaker: "me",
            text: text
        )
    )
}

private func indexEverything(in database: RecallDatabase) throws {
    let store = database.embeddings
    while true {
        let moments = try store.pendingMoments(model: model, settledBefore: later, limit: 50)
        let transcripts = try store.pendingTranscripts(
            model: model,
            settledBefore: later,
            limit: 50
        )
        if moments.isEmpty && transcripts.isEmpty { return }
        for pending in moments {
            try store.save([[1, 0]], for: pending, model: model)
        }
        for pending in transcripts {
            try store.save([[1, 0]], for: pending, model: model)
        }
    }
}

@Test func withManyIndexedRowsOnlyTheNewRowIsCheckedAndFound() throws {
    let database = try indexedDatabase(moments: 300, transcripts: 40)
    let store = database.embeddings
    let mark = try store.watermark(model: model, from: nil)
    #expect(mark.momentRowID == 300 && mark.transcriptID == 40)

    try database.moments.insert(makeMoment("the new one", at: 1_800_001_000))
    let said = try addTranscript("said just now", to: database, at: 1_000)
    let next = try store.watermark(model: model, from: mark)

    #expect(next == mark)
    let moments = try store.pendingMoments(
        model: model,
        settledBefore: later,
        limit: 16,
        after: next.momentRowID
    )
    #expect(moments.map(\.moment.text) == ["the new one"])
    let transcripts = try store.pendingTranscripts(
        model: model,
        settledBefore: later,
        limit: 16,
        after: next.transcriptID
    )
    #expect(transcripts.map(\.record) == [said])
}

@Test func whenNothingChangedRowsBelowTheWatermarkAreNotReadAgain() throws {
    let database = try indexedDatabase(moments: 20)
    let store = database.embeddings
    let mark = try store.watermark(model: model, from: nil)
    try database.database.execute(
        """
        INSERT INTO moments (rowid, id, timestamp, app_name, bundle_id, window_title, text, source)
        VALUES (0, '6F9619FF-8B86-D011-B42D-00C04FC964FF', 1000, 'Notes', 'com.apple.Notes',
                'Old', 'below the mark', 'accessibility')
        """
    )

    #expect(try store.watermark(model: model, from: mark) == mark)
    let quick = try store.pendingMoments(
        model: model,
        settledBefore: later,
        limit: 16,
        after: mark.momentRowID
    )
    #expect(quick.isEmpty)
    let full = try store.pendingMoments(model: model, settledBefore: later, limit: 16)
    #expect(full.map(\.moment.text) == ["below the mark"])
}

@Test func anIndexedMomentWhoseTextChangesIsFoundAgain() throws {
    let database = try indexedDatabase(moments: 50)
    let store = database.embeddings
    let mark = try store.watermark(model: model, from: nil)
    let old = try #require(try database.moments.moments(rowIDs: [10])[10])

    var grown = old
    grown.text = "moment 9 and a lot more"
    grown.updatedAt = old.timestamp.addingTimeInterval(5)
    try database.moments.update(grown)
    let next = try store.watermark(model: model, from: mark)

    #expect(next.generation != mark.generation)
    #expect(next.momentRowID == 9)
    let again = try store.pendingMoments(
        model: model,
        settledBefore: later,
        limit: 16,
        after: next.momentRowID
    )
    #expect(again.map(\.moment.text) == ["moment 9 and a lot more"])
}

@Test func aNewSpeakerOrADeletedRowStartsAFreshCheck() throws {
    let database = try indexedDatabase(moments: 5, transcripts: 5)
    let store = database.embeddings
    let mark = try store.watermark(model: model, from: nil)
    var record = try #require(try database.transcripts.segments(from: start, to: later).first)
    record.speaker = "Sam"

    try database.transcripts.updateSpeakers(of: [record])
    let relabelled = try store.watermark(model: model, from: mark)
    let again = try store.pendingTranscripts(
        model: model,
        settledBefore: later,
        limit: 16,
        after: relabelled.transcriptID
    )
    try database.moments.delete(from: .distantPast, to: .distantFuture)
    let deleted = try store.watermark(model: model, from: relabelled)

    #expect(relabelled.generation != mark.generation)
    #expect(again.map(\.record.speaker) == ["Sam"])
    #expect(deleted.generation != relabelled.generation)
}

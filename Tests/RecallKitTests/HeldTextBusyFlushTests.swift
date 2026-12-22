import Foundation
import RecallCore
import RecallScreen
import Testing

@testable import RecallKit
@testable import RecallStorage

@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func heldScreenTextIsSavedOnceAfterAnotherWriterHeldTheLock(otherWriterBusy: Bool) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-held-busy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()

    let acknowledged = try captureAcrossWindowSwitch(
        otherWriterBusy: otherWriterBusy,
        in: folder,
        keyStore: keyStore
    )

    let reopened = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let stored = try reopened.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(stored.map(\.windowTitle) == ["Note A", "Note B"])
    #expect(stored.map(\.text) == ["draft continues", "something else"])
    #expect(try reopened.moments.search("continues").map(\.moment.text) == ["draft continues"])
    for moment in acknowledged {
        let kept = stored.first { $0.id == moment.id }
        #expect(kept?.text.contains(moment.text) == true)
    }
}

private func captureAcrossWindowSwitch(
    otherWriterBusy: Bool,
    in folder: URL,
    keyStore: InMemoryKeyStore
) throws -> [Moment] {
    let start: TimeInterval = 1_800_000_000
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let other = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keyStore
    )
    database.database.setBusyTimeout(milliseconds: 0)
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("draft", title: "Note A", at: start),
            makeSnapshot("draft continues", title: "Note A", at: start + 2),
            makeSnapshot("something else", title: "Note B", at: start + 4),
            makeSnapshot("something else", title: "Note B", at: start + 6),
        ]),
        store: database.moments,
        exclusions: .defaults,
        shortestUpdateGap: 30
    )

    var outcomes = [try pipeline.captureOnce(), try pipeline.captureOnce()]
    #expect(outcomes.last == .held)
    if otherWriterBusy {
        try other.database.execute("BEGIN IMMEDIATE")
        var flushError: (any Error)?
        do {
            outcomes.append(try pipeline.captureOnce())
        } catch {
            flushError = error
        }
        try other.database.execute("COMMIT")
        #expect(flushError.map(BusyRetry.isBusy) == true)
    } else {
        outcomes.append(try pipeline.captureOnce())
    }
    outcomes.append(try pipeline.captureOnce())

    return outcomes.compactMap { outcome -> Moment? in
        switch outcome {
        case .saved(let moment), .updated(let moment): moment
        default: nil
        }
    }
}

@Test(.timeLimit(.minutes(5)), arguments: ["discard", "replace", "delete", "resume"])
func contentionCannotRestoreDiscardedTextOrExposeAPassword(boundary: String) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-held-busy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keys)
    let other = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keys
    )
    database.database.setBusyTimeout(milliseconds: 0)
    let value = ["Fixture", "Only", "6721"].joined()
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("draft", title: "Note A", at: 100),
            makeSnapshot("draft continues\npassword: \(value)", title: "Note A", at: 102),
            makeSnapshot("other", title: "Note B", at: 104),
        ]),
        store: database.moments,
        exclusions: .defaults,
        shortestUpdateGap: 30
    )
    _ = try pipeline.captureOnce()
    var initial = try #require(database.moments.search("draft").first?.moment)
    #expect(try pipeline.captureOnce() == .held)
    try other.database.execute("BEGIN IMMEDIATE")
    defer { try? other.database.execute("ROLLBACK") }
    for _ in 0..<3 {
        var actual: (any Error)?
        do { try pipeline.finishHeld() } catch { actual = error }
        #expect(actual.map(BusyRetry.isBusy) == true)
        #expect(try database.moments.search("continues").isEmpty)
    }
    try other.database.execute("ROLLBACK")
    switch boundary {
    case "discard":
        pipeline.forgetLastSaved()
    case "delete", "replace":
        _ = try database.moments.deleteMoments(since: .distantPast)
        if boundary == "replace" {
            initial.text = "replacement"
            try database.moments.insert(initial)
        }
    default: break
    }
    try pipeline.finishHeld()
    try pipeline.finishHeld()
    try pipeline.captureOnce()
    let reader = try RecallDatabase.open(in: folder, keyStore: keys)
    let saved = try reader.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(try reader.moments.search("continues").count == (boundary == "resume" ? 1 : 0))
    #expect(try reader.moments.search(value).isEmpty)
    #expect(saved.allSatisfy { !$0.text.contains(value) })
    #expect(saved.count == (boundary == "delete" ? 1 : 2))
    #expect(saved.last?.text == "other")
    if boundary == "replace" { #expect(saved.first?.text == "replacement") }
    if boundary == "discard" { #expect(saved.first?.text == "draft") }
    if boundary == "resume" { #expect(saved.first?.text.contains("[REDACTED:") == true) }
}

import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

private func fileState(_ folder: URL) -> [String: Int] {
    var state: [String: Int] = [:]
    for name in ["recall.db", "recall.db-wal"] {
        let path = folder.appendingPathComponent(name).path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        state[name] = (attributes?[.size] as? NSNumber)?.intValue ?? -1
    }
    return state
}

@Test func anHourOfTheSameWindowWritesNothingAfterTheFirstCapture() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-idle-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let text = (0..<60).map { "line \($0) of a document nobody is touching" }
        .joined(separator: "\n")
    let snapshots = (0..<1_800).map { step in
        makeSnapshot(text, at: 1_800_000_000 + Double(step) * 2)
    }
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: database.moments,
        exclusions: .defaults
    )
    guard case .saved = try pipeline.captureOnce() else {
        Issue.record("the first capture was not saved")
        return
    }
    let afterFirst = fileState(folder)
    let bytes = try database.databaseBytes()

    var outcomes: [CaptureOutcome] = []
    for _ in 1..<1_800 {
        outcomes.append(try pipeline.captureOnce())
    }

    #expect(outcomes.allSatisfy { $0 == .unchanged })
    #expect(fileState(folder) == afterFirst)
    #expect(try database.databaseBytes() == bytes)
    #expect(try database.moments.count() == 1)
}

import Foundation
import Testing
import os

@testable import RecallKit
@testable import RecallStorage

private struct Keys: KeyStore {
    func readKey(named name: KeyName) throws -> Data? { Data(repeating: 7, count: 32) }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private final class BusyHistory: Sendable {
    let folder: URL
    let database: RecallDatabase
    private let release = DispatchSemaphore(value: 0)
    private let held = OSAllocatedUnfairLock(initialState: false)

    var isHeld: Bool { held.withLock { $0 } }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-removal-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try RecallDatabase.open(in: folder, keyStore: Keys())
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func hold() async {
        await withCheckedContinuation { taken in
            Thread.detachNewThread { [self] in
                try? database.inTransaction {
                    held.withLock { $0 = true }
                    taken.resume()
                    _ = release.wait(timeout: .now() + 240)
                    held.withLock { $0 = false }
                }
            }
        }
    }

    func letGo() { release.signal() }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct BackupRemovalCheckTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let check = BackupRemovalCheck()

    private func answer(from history: BusyHistory, now: Date) async throws -> Bool {
        var answer: Bool?
        check.readIfDue(from: history.database, now: now) { answer = $0 }
        while true {
            if let answer { return answer }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aBusyHistoryNeverHoldsUpTheMainThread() async throws {
        let history = try BusyHistory()
        await history.hold()
        var answers: [Bool] = []

        check.readIfDue(from: history.database, now: start) { answers.append($0) }
        check.readIfDue(from: history.database, now: start + 60) { answers.append($0) }
        #expect(history.isHeld)
        #expect(answers.isEmpty)

        history.letGo()
        while answers.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(answers == [false])
        check.readIfDue(from: history.database, now: start + 29) { answers.append(!$0) }
        #expect(try await answer(from: history, now: start + 30) == false)
        #expect(answers == [false])
    }

    @Test func anAnswerFromBeforeAChangeIsDropped() async throws {
        let history = try BusyHistory()
        await history.hold()
        var old: Bool?
        check.readIfDue(from: history.database, now: start) { old = $0 }
        check.historyChanged()
        history.letGo()

        var fresh: Bool?
        while fresh == nil {
            check.readIfDue(from: history.database, now: start) { fresh = $0 }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(fresh == false)
        #expect(old == nil)
    }

    @Test func aHistoryThatCannotAnswerStillCountsAsPending() async throws {
        let history = try BusyHistory()
        #expect(try await answer(from: history, now: start) == false)
        try history.database.database.execute(
            """
            CREATE TABLE IF NOT EXISTS backup_retirement (id INTEGER PRIMARY KEY, plan BLOB);
            INSERT INTO backup_retirement (id, plan) VALUES (1, 'unreadable');
            """
        )
        #expect(try await answer(from: history, now: start + 30))
    }
}

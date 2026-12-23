import Foundation
import RecallCore
import Testing
import os

@testable import RecallKit
@testable import RecallStorage

private struct Keys: KeyStore {
    func readKey(named name: KeyName) throws -> Data? { Data(repeating: 7, count: 32) }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

@Suite(.timeLimit(.minutes(5)))
struct DeleteOnOwnThreadTests {
    private func withHistory(
        _ body: (RecallDatabase, RecentDeleter) async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-own-thread-delete-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: Keys())
        let deleter = RecentDeleter(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder)
        )
        try await body(database, deleter)
    }

    private func page(at time: Date) -> Moment {
        Moment(
            timestamp: time,
            appName: "Notes",
            bundleID: "test.Notes",
            windowTitle: "Page",
            text: "words",
            source: .accessibility
        )
    }

    @Test func deletesThatWaitLeaveTheSharedThreadsFree() async throws {
        try await withHistory { database, deleter in
            let count = ProcessInfo.processInfo.activeProcessorCount * 2
            let arrived = OSAllocatedUnfairLock(initialState: 0)
            let held = AsyncStream.makeStream(of: Int.self)
            await withCheckedContinuation { taken in
                Thread.detachNewThread {
                    try? database.inTransaction {
                        taken.resume()
                        let deadline = Date().addingTimeInterval(200)
                        while arrived.withLock({ $0 }) < count, Date() < deadline {
                            Thread.sleep(forTimeInterval: 0.005)
                        }
                        held.continuation.yield(arrived.withLock { $0 })
                        held.continuation.finish()
                    }
                }
            }
            let period = DeletionPeriod(minutes: 5)
            let deletes = (0..<count).map { _ in
                Task {
                    await deleter.onOwnThread(period, isRetry: false) {
                        arrived.withLock { $0 += 1 }
                        return true
                    }
                }
            }
            #expect(await held.stream.first { _ in true } == count)
            for delete in deletes {
                let report = try await delete.value.get()
                #expect(report != nil)
            }
        }
    }

    @Test func aDeleteAnswersAsBefore() async throws {
        try await withHistory { database, deleter in
            let now = Date()
            try database.moments.insert(page(at: now.addingTimeInterval(-60)))
            let period = DeletionPeriod(minutes: 5, now: now)

            let gone = await deleter.onOwnThread(period, isRetry: false) { false }
            #expect(try gone.get() == nil)
            #expect(try database.moments.count() == 1)

            let late = DeletionPeriod(minutes: 5, now: now, instant: .now - .seconds(3_600))
            let refused = await deleter.onOwnThread(late, isRetry: true) { true }
            #expect(throws: ClockSetBack.self) { try refused.get() }
            #expect(try database.moments.count() == 1)

            let deleted = await deleter.onOwnThread(period, isRetry: false) { true }
            #expect(try deleted.get()?.records.moments == 1)
            #expect(try database.moments.count() == 0)
        }
    }
}

import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let endless = """
    WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers)
    SELECT count(*) FROM numbers
    """

@Test(.timeLimit(.minutes(15)))
func aReplacedSearchStopsInsideTheDatabaseAndLeavesItUsable() async throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.moments.insert(makeMoment("violet"))
    let started = DispatchSemaphore(value: 0)
    let search = Task.detached {
        try database.database.whileWanted {
            let statement = try database.database.prepare(endless)
            started.signal()
            _ = try statement.step()
        }
    }
    await Task.detached { waitFor(started) }.value
    search.cancel()

    await #expect(throws: CancellationError.self) { try await search.value }

    #expect(try database.moments.search("violet").count == 1)
    try database.moments.insert(makeMoment("violet again", at: 1_800_000_100))
    #expect(try database.moments.search("violet").count == 2)
}

private func waitFor(_ semaphore: DispatchSemaphore) { semaphore.wait() }

@Test func aSearchReplacedBeforeItsTurnNeverRuns() async throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.moments.insert(makeMoment("violet"))
    let search = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try database.moments.search("violet").count
    }
    await #expect(throws: CancellationError.self) { _ = try await search.value }
    let speech = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try database.transcripts.search("violet").count
    }
    await #expect(throws: CancellationError.self) { _ = try await speech.value }
}

@Test func aWriteInACancelledTaskIsNotStopped() async throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let save = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try database.moments.insert(makeMoment("violet"))
    }
    try await save.value
    #expect(try database.moments.search("violet").count == 1)
}

@Test func aLongWriteAfterASearchIsNotStoppedInACancelledTask() async throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.moments.insert(makeMoment("violet"))
    #expect(try database.moments.search("violet").count == 1)
    let save = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try database.database.inTransaction {
            try database.database.execute(
                """
                UPDATE moments SET window_title = 'kept' WHERE 200000 = (
                    WITH RECURSIVE numbers(n) AS (
                        SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 200000
                    )
                    SELECT count(*) FROM numbers
                )
                """
            )
        }
    }
    try await save.value
    #expect(try database.moments.search("violet").first?.moment.windowTitle == "kept")
}

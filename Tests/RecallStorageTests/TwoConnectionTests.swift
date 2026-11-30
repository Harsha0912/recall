import Foundation
import RecallCore
import Testing

@testable import RecallStorage

/// The app and `recall capture` open the same file at the same time. These
/// tests open two connections to one file, the way those two programs do.

/// Lets a test hand a connection to another thread. Only that thread uses it
/// while the test waits, so sharing it is safe here.
private final class Shared<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private let insertSQL = """
    INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
    VALUES (lower(hex(randomblob(16))), 0, 'Notes', 'com.apple.Notes', '', 'x', 'accessibility')
    """

@Test func secondWriterWaitsForTheFirstWriterToCommit() async throws {
    let database = try TempDatabase()
    _ = try database.open()
    let key = try #require(try database.keyStore.readKey())
    let first = Shared(try Database(url: database.url, key: key))
    let second = Shared(try Database(url: database.url, key: key))

    try first.value.execute("BEGIN IMMEDIATE")
    try first.value.execute(insertSQL)
    let committed = DispatchSemaphore(value: 0)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
        try? first.value.execute("COMMIT")
        committed.signal()
    }

    // Without a busy timeout this fails at once with "database is locked".
    // The waiting insert and the wait for the commit block their thread, so
    // they run on GCD, not on the threads Swift concurrency shares.
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        DispatchQueue.global().async {
            continuation.resume(
                with: Result {
                    try second.value.execute(insertSQL)
                    committed.wait()
                }
            )
        }
    }
    #expect(try database.open().count() == 2)
}

@Test func twoStoresOnOneFileCanTakeTurnsWriting() throws {
    let database = try TempDatabase()
    let app = try database.open()
    let cli = try database.open()

    for index in 0..<20 {
        try (index.isMultiple(of: 2) ? app : cli).insert(makeMoment("turn \(index)"))
    }

    #expect(try app.count() == 20)
    #expect(try cli.search("turn").count == 20)
}

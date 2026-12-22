import Foundation
import RecallCore
import RecallStorage

public final class RepeatedLines: @unchecked Sendable {
    private struct Entry {
        var lines: Set<String>
        var at: Date
        var deletions: Int64
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init() {}

    func byApp(for shown: [Moment], in database: RecallDatabase, now: Date = Date()) throws
        -> [String: Set<String>]
    {
        let deletions = try database.embeddings.deletions()
        var result: [String: Set<String>] = [:]
        var missing: [Moment] = []
        lock.withLock {
            entries = entries.filter {
                $0.value.deletions == deletions
                    && (0..<EmbeddingIndexer.chromeLifetime)
                        .contains(now.timeIntervalSince($0.value.at))
            }
            for moment in shown {
                let key = EmbeddingIndexer.appKey(moment)
                if let entry = entries[key] {
                    result[key] = entry.lines
                } else {
                    missing.append(moment)
                }
            }
        }
        let found = try EmbeddingIndexer.chromeByApp(for: missing, moments: database.moments)
        lock.withLock {
            for (key, lines) in found {
                entries[key] = Entry(lines: lines, at: now, deletions: deletions)
            }
        }
        return result.merging(found) { _, new in new }
    }
}

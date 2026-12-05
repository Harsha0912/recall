import Foundation
import RecallCore
import RecallStorage

public struct BudgetReport: Equatable, Sendable {
    public var budget: Int64
    public var before: Int64
    public var after: Int64
    public var videoSegments: [VideoSegment] = []
    public var audioSegments: [AudioSegment] = []
    public var textRecords = 0
    public var deletesOldText: Bool

    public init(budget: Int64, before: Int64, after: Int64, deletesOldText: Bool) {
        self.budget = budget
        self.before = before
        self.after = after
        self.deletesOldText = deletesOldText
    }

    public var isOver: Bool { after > budget }

    public var summary: String {
        guard before > budget else {
            return "Disk use \(Bytes.text(before)) is under the \(Bytes.text(budget)) budget."
        }
        var deleted = [
            "\(videoSegments.count) video files", "\(audioSegments.count) audio files",
        ]
        if textRecords > 0 {
            deleted.append("\(textRecords) text records")
        }
        let line =
            "Disk use \(Bytes.text(before)) was over the \(Bytes.text(budget)) budget: deleted "
            + deleted.joined(separator: ", ") + ", oldest first, now \(Bytes.text(after))."
        guard isOver else { return line }
        let reason =
            deletesOldText
            ? "nothing older is left to delete"
            : "old text is kept because storage.deleteOldTextWhenFull is off"
        return line + " Still over budget: \(reason). Recording continues."
    }
}

struct StorageBudget {
    let database: RecallDatabase
    let mediaFolder: MediaFolder
    let budget: Int64
    let deletesOldText: Bool

    func enforce(now: Date) throws -> BudgetReport {
        var sizes = try measure(now: now)
        var report = BudgetReport(
            budget: budget,
            before: sizes.total,
            after: sizes.total,
            deletesOldText: deletesOldText
        )
        guard sizes.total > budget else { return report }
        report.videoSegments = try deleteOldestVideo(over: sizes.total - budget)
        sizes = try measure(now: now)
        if sizes.total > budget {
            report.audioSegments = try deleteOldestAudio(over: sizes.total - budget)
            sizes = try measure(now: now)
        }
        if sizes.total > budget, deletesOldText {
            report.textRecords = try deleteOldestText(over: sizes.total - budget, sizes: sizes)
            sizes = try measure(now: now)
        }
        report.after = sizes.total
        return report
    }

    private func measure(now: Date) throws -> StoreSizes {
        try StorageUsage.measure(
            dataDirectory: mediaFolder.dataDirectory,
            database: database,
            now: now
        ).sizes
    }

    private func deleteOldestVideo(over excess: Int64) throws -> [VideoSegment] {
        let oldest = try database.video.segments(from: .distantPast, to: .distantFuture)
            .sorted { $0.endedAt < $1.endedAt }
        guard let last = Self.prefix(of: oldest, covering: excess, bytes: { Int64($0.bytes) }).last
        else { return [] }
        let deleted = try database.inTransaction {
            try database.video.deleteSegments(endedBefore: last.endedAt.addingTimeInterval(0.001))
        }
        deleteFiles(deleted.map(\.file))
        return deleted
    }

    private func deleteOldestAudio(over excess: Int64) throws -> [AudioSegment] {
        let oldest = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
            .sorted { $0.startedAt < $1.startedAt }
        let chosen = Self.prefix(of: oldest, covering: excess, bytes: { Int64($0.bytes) })
        let deleted = try database.inTransaction {
            try chosen.compactMap { segment in
                try segment.id.flatMap { try database.audioSegments.delete(id: $0) }
            }
        }
        deleteFiles(deleted.map(\.file))
        return deleted
    }

    private func deleteOldestText(over excess: Int64, sizes: StoreSizes) throws -> Int {
        let rows = try database.recentRows(since: .distantFuture).allTextRows
        guard rows > 0 else { return 0 }
        let perRecord = max(1, (sizes.text + sizes.vectors) / Int64(rows))
        let wanted = Int((excess + perRecord - 1) / perRecord)
        guard let cutoff = try database.momentTime(oldestPlus: wanted) else {
            let deleted = try database.deleteRecords(from: .distantPast, to: .distantFuture)
            return deleted.moments + deleted.transcriptSegments
        }
        let deleted = try database.deleteRecords(from: .distantPast, to: cutoff)
        return deleted.moments + deleted.transcriptSegments
    }

    private func deleteFiles(_ files: [String]) {
        for file in files {
            try? mediaFolder.delete(file)
        }
    }

    static func prefix<Item>(of items: [Item], covering excess: Int64, bytes: (Item) -> Int64)
        -> [Item]
    {
        var chosen: [Item] = []
        var freed: Int64 = 0
        for item in items where freed < excess {
            chosen.append(item)
            freed += bytes(item)
        }
        return chosen
    }
}

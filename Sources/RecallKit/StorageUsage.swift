import Foundation
import RecallStorage

public struct StoreSizes: Equatable, Sendable {
    public var text: Int64
    public var vectors: Int64
    public var video: Int64
    public var audio: Int64
    public var backups: Int64
    public var journal: Int64

    public init(
        text: Int64 = 0,
        vectors: Int64 = 0,
        video: Int64 = 0,
        audio: Int64 = 0,
        backups: Int64 = 0,
        journal: Int64 = 0
    ) {
        self.text = text
        self.vectors = vectors
        self.video = video
        self.audio = audio
        self.backups = backups
        self.journal = journal
    }

    public var total: Int64 { text + vectors + video + audio + backups + journal }

    var parts: String {
        var parts =
            "text \(Bytes.text(text)), vectors \(Bytes.text(vectors)), "
            + "video \(Bytes.text(video)), audio \(Bytes.text(audio))"
        if backups > 0 { parts += ", copies from before an upgrade \(Bytes.text(backups))" }
        if journal > 0 { parts += ", unmerged writes \(Bytes.text(journal))" }
        return parts
    }
}

public struct StorageUsage: Equatable, Sendable {
    public static let growthWindow: TimeInterval = 3 * day
    public static let shortestHistory: TimeInterval = 60 * 60
    static let day: TimeInterval = 24 * 60 * 60

    public var sizes: StoreSizes
    public var perDay: StoreSizes?

    public init(sizes: StoreSizes, perDay: StoreSizes? = nil) {
        self.sizes = sizes
        self.perDay = perDay
    }

    public static func measure(
        dataDirectory: URL,
        database: RecallDatabase?,
        now: Date = Date(),
        growth includesGrowth: Bool = true
    ) throws -> StorageUsage {
        let media = MediaFolder(dataDirectory: dataDirectory)
        let stored = try database?.databaseBytes() ?? DatabaseBytes(text: 0, vectors: 0)
        let sizes = StoreSizes(
            text: stored.text,
            vectors: stored.vectors,
            video: media.bytes(of: .video) + CoverageRetention.bytes(in: media),
            audio: media.bytes(of: .audio),
            backups: DatabaseUpgrade.backupBytes(in: dataDirectory),
            journal: DatabaseUpgrade.journalBytes(
                in: dataDirectory,
                excludingLiveBytes: stored.text + stored.vectors
            )
        )
        let since = now.addingTimeInterval(-growthWindow)
        guard includesGrowth, let recent = try database?.recentRows(since: since) else {
            return StorageUsage(sizes: sizes)
        }
        return StorageUsage(sizes: sizes, perDay: growth(sizes, recent: recent, now: now))
    }

    static func growth(_ sizes: StoreSizes, recent: RecentRows, now: Date) -> StoreSizes? {
        guard let oldest = recent.oldest else { return nil }
        let span = min(growthWindow, now.timeIntervalSince(oldest))
        guard span >= shortestHistory else { return nil }
        let scale = day / span
        let rows = Double(max(recent.allTextRows, 1))
        let share = Double(recent.textRows) / rows
        return StoreSizes(
            text: Int64(Double(sizes.text) * share * scale),
            vectors: Int64(Double(sizes.vectors) * share * scale),
            video: Int64(Double(recent.videoBytes) * scale),
            audio: Int64(Double(recent.audioBytes) * scale)
        )
    }

    public func lines(budget: Int64?, plan: BudgetPlan? = nil) -> [String] {
        let against = budget.map { " of \(Bytes.text($0)) budget" } ?? ""
        var lines = ["Disk use:      \(sizes.parts), total \(Bytes.text(sizes.total))\(against)"]
        if let perDay {
            var line = "Growth:        about \(Bytes.text(perDay.total)) a day (\(perDay.parts))"
            if let budget, let days = daysLeft(budget: budget, used: plan?.sizes.total) {
                line += ", budget reached in about \(days) days"
            }
            lines.append(line)
        } else {
            lines.append("Growth:        not enough history yet to say")
        }
        if let plan, plan.sizes.total < sizes.total {
            lines.append(
                "Not counted:   \(Bytes.text(sizes.total - plan.sizes.total)) of database copies "
                    + "and of recordings from before this history or before a restore. They don’t "
                    + "count toward the budget."
            )
        }
        if let line = plan?.statusLine {
            lines.append(line)
        }
        return lines
    }

    func daysLeft(budget: Int64, used counted: Int64? = nil) -> Int? {
        let used = counted ?? sizes.total
        guard let perDay, perDay.total > 0, used < budget else { return nil }
        return max(1, Int((Double(budget - used) / Double(perDay.total)).rounded(.down)))
    }
}

public enum Bytes {
    public static func text(_ bytes: Int64) -> String {
        let megabytes = Double(bytes) / 1_000_000
        if megabytes >= 1_000 {
            return String(format: "%.1f GB", megabytes / 1_000)
        }
        return String(format: "%.1f MB", megabytes)
    }
}

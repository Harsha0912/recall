import Foundation
import RecallStorage

public struct StoreSizes: Equatable, Sendable {
    public var text: Int64
    public var vectors: Int64
    public var video: Int64
    public var audio: Int64

    public init(text: Int64 = 0, vectors: Int64 = 0, video: Int64 = 0, audio: Int64 = 0) {
        self.text = text
        self.vectors = vectors
        self.video = video
        self.audio = audio
    }

    public var total: Int64 { text + vectors + video + audio }

    var parts: String {
        "text \(Bytes.text(text)), vectors \(Bytes.text(vectors)), "
            + "video \(Bytes.text(video)), audio \(Bytes.text(audio))"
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
        now: Date = Date()
    ) throws -> StorageUsage {
        let media = MediaFolder(dataDirectory: dataDirectory)
        let stored = try database?.databaseBytes() ?? DatabaseBytes(text: 0, vectors: 0)
        let sizes = StoreSizes(
            text: stored.text,
            vectors: stored.vectors,
            video: media.bytes(of: .video),
            audio: media.bytes(of: .audio)
        )
        let since = now.addingTimeInterval(-growthWindow)
        guard let recent = try database?.recentRows(since: since) else {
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

    public func lines(budget: Int64?, deletesOldText: Bool) -> [String] {
        let against = budget.map { " of \(Bytes.text($0)) budget" } ?? ""
        var lines = ["Disk use:      \(sizes.parts), total \(Bytes.text(sizes.total))\(against)"]
        if let perDay {
            var line = "Growth:        about \(Bytes.text(perDay.total)) a day (\(perDay.parts))"
            if let budget, let days = daysLeft(budget: budget) {
                line += ", budget reached in about \(days) days"
            }
            lines.append(line)
        } else {
            lines.append("Growth:        not enough history yet to say")
        }
        if let budget, sizes.total > budget {
            lines.append(overBudgetLine(budget: budget, deletesOldText: deletesOldText))
        }
        return lines
    }

    func daysLeft(budget: Int64) -> Int? {
        guard let perDay, perDay.total > 0, sizes.total < budget else { return nil }
        return max(1, Int((Double(budget - sizes.total) / Double(perDay.total)).rounded(.down)))
    }

    private func overBudgetLine(budget: Int64, deletesOldText: Bool) -> String {
        let start = "Over budget:   \(Bytes.text(sizes.total)) of \(Bytes.text(budget)). "
        if sizes.video + sizes.audio > 0 {
            let text = deletesOldText ? ", then the oldest text." : "."
            return start + "Recall keeps recording; its next retention run deletes the oldest "
                + "video, then the oldest audio" + text
        }
        if deletesOldText {
            return start + "Recall keeps recording; its next retention run deletes the oldest text."
        }
        return start + "Only text is left and old text is kept (storage.deleteOldTextWhenFull is "
            + "off), so Recall keeps recording past the budget."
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

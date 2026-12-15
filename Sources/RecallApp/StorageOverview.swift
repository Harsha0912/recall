import Foundation
import RecallCore
import RecallKit

struct StorageOverview: Equatable, Sendable {
    static let lowDiskBytes: Int64 = 10_000_000_000

    struct Part: Equatable, Identifiable, Sendable {
        let name: String
        let bytes: Int64
        var id: String { name }
    }

    struct Keep: Equatable, Identifiable {
        let kind: String
        let days: String
        var id: String { kind }
    }

    let usage: StorageUsage
    let budget: Int64?
    let free: Int64?
    let policy: RetentionPolicy

    var parts: [Part] {
        let sizes = usage.sizes
        return [
            Part(name: "Text", bytes: sizes.text),
            Part(name: "Search index", bytes: sizes.vectors),
            Part(name: "Video", bytes: sizes.video),
            Part(name: "Audio", bytes: sizes.audio),
            Part(name: "Other", bytes: sizes.backups + sizes.journal),
        ]
        .filter { $0.bytes > 0 }
    }

    var summary: String {
        let used = Bytes.text(usage.sizes.total)
        guard let budget else { return "Recall uses \(used) on this Mac." }
        var line = "Recall uses \(used) of its \(Bytes.text(budget)) limit."
        if let days = usage.daysLeft(budget: budget) {
            line += " At this pace it reaches the limit in about \(days) days."
        }
        return line
    }

    var lowDiskWarning: String? {
        guard let free, free < Self.lowDiskBytes else { return nil }
        return "Your Mac has only \(Bytes.text(free)) free. When Recall reaches its limit it "
            + "deletes the oldest video and audio, keeping the last 24 hours. Lower the limit, "
            + "or keep video for fewer days, to free space sooner."
    }

    var keeps: [Keep] {
        [
            Keep(kind: "Video", days: Self.days(policy.videoDays)),
            Keep(kind: "Audio", days: Self.days(policy.audioDays)),
            Keep(kind: "Text", days: policy.textDays.map(Self.days) ?? "Always"),
        ]
    }

    private static func days(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }
}

import Foundation
import RecallCore
import RecallKit

@testable import RecallAudio
@testable import RecallScreen
@testable import RecallStorage

struct FullRow: Codable, Equatable {
    var id: UUID
    var start: Date
}

struct FullRecord: Codable {
    var limit: Int64
    var excess: Int64
    var oldText: Int64
    var fills: [FullRow]
}

enum KnownFull {
    static let app = "invalid.known.fill"
    static let limit: Int64 = 1_000_000_000

    static func fills(_ database: RecallDatabase) throws -> [FullRow] {
        try database.moments.moments(from: .distantPast, to: .distantFuture)
            .filter { $0.bundleID == app }
            .map { FullRow(id: $0.id, start: $0.timestamp) }
            .sorted { $0.start < $1.start }
    }

    static func file() throws -> URL {
        guard let folder = KnownHistory.folder else { throw CocoaError(.fileNoSuchFile) }
        return folder.appendingPathComponent("full.json")
    }

    static func sizes(_ database: RecallDatabase, _ folder: URL) throws -> StoreSizes {
        try StorageUsage.measure(dataDirectory: folder, database: database, growth: false).sizes
    }

    static func text(_ index: Int) -> String {
        var next = UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15
        var lines: [String] = []
        var size = 0
        while size < 18_000 {
            var words: [String] = []
            for _ in 0..<12 {
                next = next &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                words.append("f" + String(KnownHistory.word(Int((next >> 40) % 6_000)).dropFirst(2)))
            }
            let line = words.joined(separator: " ")
            size += line.utf8.count + 1
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    static func seed(_ database: RecallDatabase, _ files: EncryptedFileStore, _ data: URL) throws {
        let now = Date()
        let count = 3_000
        for index in 0..<count {
            let age = (120.5 - Double(index) / Double(count) * 118) * 86_400
            let start = now.addingTimeInterval(-age)
            try database.moments.insert(
                Moment(
                    timestamp: start,
                    appName: "Fill",
                    bundleID: app,
                    windowTitle: "Fill \(index)",
                    text: text(index),
                    source: .accessibility,
                    updatedAt: start.addingTimeInterval(5)
                )
            )
        }
        try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let day = now.addingTimeInterval(-86_400)
        let measured = try sizes(database, data)
        let oldVideo = try database.video.segments(from: .distantPast, to: day)
            .filter { $0.endedAt <= day }.reduce(0) { $0 + $1.bytes }
        let oldSound = try database.audioSegments.segments(from: .distantPast, to: day)
            .filter { $0.endedAt <= day }.reduce(0) { $0 + $1.bytes }
        let excess = measured.text * 2 / 5
        let wanted = limit + excess + Int64(oldVideo + oldSound) - measured.total
        guard wanted > 100_000_000 else {
            KnownHistory.say("WRONG text takes \(measured.total) bytes, no room for the test")
            return
        }
        for part in 0..<12 {
            var block = Data(count: Int(wanted) / 12)
            block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            let start = now.addingTimeInterval(-Double(part + 1) * 4_000 - 200)
            let file = try files.write(
                block,
                kind: .video,
                startedAt: start,
                fileExtension: "mp4"
            )
            _ = try database.insertVideo(
                VideoSegment(
                    displayID: 9,
                    file: file,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(20),
                    bytes: try files.folder.url(for: file).fileSize(),
                    width: 640,
                    height: 384
                ),
                frames: []
            )
        }
        let record = FullRecord(
            limit: limit,
            excess: excess,
            oldText: measured.text,
            fills: try fills(database)
        )
        try JSONEncoder().encode(record).write(to: file(), options: .atomic)
        let total = try sizes(database, data).total
        KnownHistory.say(
            "FULL \(record.fills.count) long texts, text \(Bytes.text(measured.text)), "
                + "total \(Bytes.text(total)), limit \(Bytes.text(limit)), "
                + "over by about \(Bytes.text(excess)) once old video and sound are gone"
        )
    }

    static func check(
        _ database: RecallDatabase,
        _ files: EncryptedFileStore,
        _ data: URL
    ) async throws {
        let record = try JSONDecoder().decode(FullRecord.self, from: Data(contentsOf: file()))
        let before = try KnownHistory.saved()
        let state = try await KnownHistory.state(database, files)
        let items = try KnownHistory.items()
        let day = Date().addingTimeInterval(-86_400)
        let left = try fills(database)
        let gone = record.fills.filter { !left.contains($0) }
        let texts = items.filter { before.text.contains($0.word) }
        let goneTexts = texts.filter { !state.text.contains($0.word) }
        let keptTexts = texts.filter { state.text.contains($0.word) }
        let newestGone = (gone + goneTexts.map { FullRow(id: $0.moment, start: $0.start) })
            .map(\.start).max() ?? .distantPast
        let oldestLeft = (left + keptTexts.map { FullRow(id: $0.moment, start: $0.start) })
            .map(\.start).min() ?? .distantFuture
        let now = try sizes(database, data)
        let onlyOldest = !gone.isEmpty && newestGone < oldestLeft && newestGone < day
        KnownHistory.say(
            "\(onlyOldest ? "RIGHT" : "WRONG") only the oldest text went: "
                + "\(gone.count) of \(record.fills.count) long and "
                + "\(goneTexts.count) of \(texts.count) short texts, "
                + "newest gone \(hours(newestGone)) h old, oldest left \(hours(oldestLeft)) h old"
        )
        var wrong: [String] = []
        for ((kind, here), (_, old)) in zip(state.kinds, before.kinds) {
            let isMedia = ["pictures", "video files", "sound", "sound files"].contains(kind)
            for item in items where old.contains(item.word) {
                if isMedia, abs(item.end.timeIntervalSince(day)) < 600 { continue }
                let goes = isMedia ? item.end < day : item.start < oldestLeft
                if here.contains(item.word) == goes {
                    wrong.append(
                        "\(kind) \(hours(item.start)) h old \(goes ? "still there" : "gone")"
                    )
                }
            }
        }
        KnownHistory.say(
            "\(wrong.isEmpty ? "RIGHT" : "WRONG") the rest: left "
                + state.kinds.map { "\($0.0) \($0.1.count)" }.joined(separator: ", ")
        )
        if !wrong.isEmpty {
            KnownHistory.say(
                "  NOT AS EXPECTED \(wrong.count): " + wrong.prefix(12).joined(separator: "; ")
            )
        }
        let over = now.total - record.limit
        let slack = max(record.excess / 5, 10_000_000)
        KnownHistory.say(
            "\(over <= slack / 4 && over >= -slack ? "RIGHT" : "WRONG") only as much as needed: "
                + "total \(Bytes.text(now.total)) for a limit of \(Bytes.text(record.limit)), "
                + "needed about \(Bytes.text(record.excess)) of \(Bytes.text(record.oldText)) text, "
                + "text now \(Bytes.text(now.text)), unmerged \(Bytes.text(now.journal))"
        )
        let recent = try database.video.segments(from: day, to: .distantFuture)
            .filter { $0.displayID == 9 }
            .filter {
                guard let url = try? files.folder.url(for: $0.file) else { return false }
                return FileManager.default.fileExists(atPath: url.path)
            }
        KnownHistory.say(
            "\(recent.count == 12 ? "RIGHT" : "WRONG") video from the last 24 hours: "
                + "\(recent.count) of 12 left"
        )
        try KnownHistory.save(state)
        var after = record
        after.fills = left
        try JSONEncoder().encode(after).write(to: file(), options: .atomic)
    }

    static func checkSame(_ database: RecallDatabase) throws {
        let record = try JSONDecoder().decode(FullRecord.self, from: Data(contentsOf: file()))
        let now = try fills(database)
        KnownHistory.say(
            "\(now == record.fills ? "RIGHT" : "WRONG") long texts after a restart: "
                + "\(now.count) of \(record.fills.count)"
        )
    }

    private static func hours(_ date: Date) -> Int {
        Int(min(max(-date.timeIntervalSinceNow, -1e9), 1e9) / 3_600)
    }
}

import AppKit
import CryptoKit
import Foundation
import RecallCore
import RecallKit

@testable import RecallScreen
@testable import RecallStorage

struct OwnPage: Codable, Equatable {
    var title: String
    var text: String
    var red: Double
    var green: Double
    var blue: Double
}

struct OwnRow: Codable, Equatable {
    var id: UUID
    var title: String
    var text: String
    var start: Date
    var end: Date
    var isEmptied: Bool { title.isEmpty && text.isEmpty }
}

struct OwnFilm: Codable, Equatable {
    var file: String
    var start: Date
    var end: Date
}

struct OwnRecords: Codable {
    var rows: [OwnRow]
    var films: [OwnFilm]
}

@MainActor
enum KnownOwn {
    enum Paint { case magenta, green }

    static var paint = Paint.magenta
    static var turns = 0
    static var sawMagenta = false
    nonisolated static let longTitle = "Long window"
    static let stage = "invalid.stage.pages"
    nonisolated static let readable = 50_000

    nonisolated static func word(_ index: Int) -> String {
        "ow" + KnownHistory.word(index).dropFirst(2).dropLast(2) + "nq"
    }

    nonisolated static func line(_ word: String, _ index: Int) -> String {
        "\(word) line ln\(index)own about a quiet garden and a slow river"
    }

    static func show(_ title: String, _ text: String) throws {
        guard let folder = KnownHistory.folder else { return }
        let isMagenta = paint == .magenta
        let page = OwnPage(
            title: title,
            text: text,
            red: isMagenta ? 1 : 0,
            green: isMagenta ? 0 : 1,
            blue: isMagenta ? 1 : 0
        )
        try JSONEncoder().encode(page)
            .write(to: folder.appendingPathComponent("page.json"), options: .atomic)
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != stage {
            NSRunningApplication.runningApplications(withBundleIdentifier: stage).first?
                .activate(options: [.activateIgnoringOtherApps])
        }
    }

    static func showNext() throws {
        turns += 1
        let word = word(turns)
        try show("Own page \(word)", (0..<6).map { line(word, $0) }.joined(separator: "\n"))
    }

    static func pages(until end: Date, every seconds: Double) async throws {
        while Date().addingTimeInterval(seconds) <= end {
            try showNext()
            try await Task.sleep(for: .seconds(seconds))
        }
        let left = end.timeIntervalSinceNow
        if left > 0 { try await Task.sleep(for: .seconds(left)) }
    }

    static func long(_ name: String) async throws {
        turns += 1
        let word = word(turns)
        var text = ""
        var next = 0
        func add(_ characters: Int) {
            let goal = text.count + characters
            while text.count < goal {
                if !text.isEmpty { text += "\n" }
                text += line(word, next)
                next += 1
            }
        }
        let began = Date()
        for (step, characters) in [60_000, 600, 22_000, 22_000, 600].enumerated() {
            let due = began.addingTimeInterval(Double(step) * 75)
            let left = due.timeIntervalSinceNow
            if left > 0 { try await Task.sleep(for: .seconds(left)) }
            add(characters)
            try show("\(longTitle) \(name)", text)
        }
        let left = began.addingTimeInterval(360).timeIntervalSinceNow
        if left > 0 { try await Task.sleep(for: .seconds(left)) }
    }

    nonisolated static func records(_ database: RecallDatabase) throws -> OwnRecords {
        let known = Set(try KnownHistory.items().map(\.video))
        return OwnRecords(
            rows: try database.moments.moments(from: .distantPast, to: .distantFuture)
                .filter { !$0.bundleID.hasPrefix("invalid.known.") }
                .map {
                    OwnRow(
                        id: $0.id,
                        title: $0.windowTitle,
                        text: $0.text,
                        start: $0.timestamp,
                        end: max($0.timestamp, $0.updatedAt ?? $0.timestamp)
                    )
                },
            films: try database.video.segments(from: .distantPast, to: .distantFuture)
                .filter { !known.contains($0.file) }
                .map { OwnFilm(file: $0.file, start: $0.startedAt, end: $0.endedAt) }
        )
    }

    nonisolated static func lines(of text: String) -> [Substring] {
        text.split(separator: "\n")
    }

    nonisolated static func staysPart(_ row: OwnRow, among parts: [OwnRow]) -> Bool {
        let all = parts.flatMap { lines(of: $0.text) }
        var readable = Set<Substring>()
        var room = Self.readable
        for line in all.reversed() {
            room -= line.count + 1
            guard room >= 0 else { break }
            readable.insert(line)
        }
        let own = lines(of: row.text)
        return own.count(where: readable.contains) * 2 < own.count
    }

    nonisolated static func magenta(in image: CGImage) -> Double {
        let (width, height) = (64, 40)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        let count = stride(from: 0, to: pixels.count, by: 4).count {
            pixels[$0] > 170 && pixels[$0 + 1] < 110 && pixels[$0 + 2] > 170
        }
        return Double(count) / Double(width * height)
    }

    nonisolated static func magentaFrames(
        _ database: RecallDatabase,
        _ files: EncryptedFileStore,
        since start: Date,
        most: Int = .max
    ) async throws -> (all: Int, magenta: Int, unread: Int) {
        let known = Set(try KnownHistory.items().map(\.video))
        let own = Set(
            try database.video.segments(from: .distantPast, to: .distantFuture)
                .filter { !known.contains($0.file) }.compactMap(\.id)
        )
        let frames = try database.video.frames(from: start, to: .distantFuture)
            .filter { own.contains($0.videoSegmentID) }
        let reader = FrameReader(database: database, files: files)
        var magenta = 0
        var unread = 0
        for frame in frames.suffix(most) {
            guard let image = try? await reader.image(of: frame) else {
                unread += 1
                continue
            }
            if Self.magenta(in: image) > 0.05 { magenta += 1 }
        }
        return (frames.count, magenta, unread)
    }

    static func write(_ records: OwnRecords) throws {
        guard let folder = KnownHistory.folder else { return }
        try JSONEncoder().encode(records)
            .write(to: folder.appendingPathComponent("own.json"), options: .atomic)
    }

    static func saved() throws -> OwnRecords {
        guard let folder = KnownHistory.folder else { return OwnRecords(rows: [], films: []) }
        return try JSONDecoder().decode(
            OwnRecords.self,
            from: Data(contentsOf: folder.appendingPathComponent("own.json"))
        )
    }

    static func delete(
        _ minutes: Int,
        long name: String?,
        fewest: Int,
        _ delegate: AppDelegate,
        _ context: CaptureContext
    ) async throws -> Date? {
        let database = context.database
        let files = try context.mediaFiles.store()
        paint = .green
        try showNext()
        try await Task.sleep(for: .seconds(6))
        let before = try records(database)
        let newestFilm = before.films.map(\.end).max()
        let expectedStart = Date().addingTimeInterval(-Double(minutes) * 60)
        let old = try await Task.detached {
            try await magentaFrames(database, files, since: expectedStart, most: 8)
        }.value
        sawMagenta = old.magenta > 0
        let lines = delegate.controller.state.sourceLines.map { String($0.prefix(120)) }
        KnownHistory.say("OWN before \(minutes): \(before.rows.count) moments, \(before.films.count) saved videos")
        KnownHistory.say("OWN recorder: " + lines.filter { $0.contains("rame") }.joined(separator: " / "))
        guard let (clicked, answer) = try await click(minutes, delegate) else { return nil }
        KnownHistory.say("RESULT \(answer.prefix(420))")
        let start = clicked.addingTimeInterval(-Double(minutes) * 60)
        let unsaved = newestFilm.map { clicked.timeIntervalSince($0) }
        KnownHistory.say(
            "OWN video being recorded at the click: "
                + (unsaved.map { "\(Int($0)) s not saved yet" } ?? "nothing saved yet")
                + ", saved pictures from the period \(old.all), \(old.magenta) of the last 8 magenta, unread \(old.unread)"
        )
        let after = try records(database)
        let now = Dictionary(after.rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let parts = before.rows.filter { row in
            name.map { row.title == "\(longTitle) \($0)" } == true
        }.sorted { $0.start < $1.start }
        var tooMuch: [String] = []
        var tooLittle: [String] = []
        var mustGo = 0
        var close = 0
        var emptied = 0
        for row in before.rows where !row.isEmptied {
            let isHere = now[row.id].map { $0.text == row.text && $0.title == row.title } == true
            if now[row.id]?.isEmptied == true { emptied += 1 }
            let isPart = parts.contains(row)
            let goes: Bool
            if row.end >= start {
                if abs(row.end.timeIntervalSince(start)) < 3 {
                    close += 1
                    continue
                }
                goes = true
            } else if isPart {
                goes = !staysPart(row, among: parts)
            } else if name == nil, start.timeIntervalSince(row.end) < 40 {
                close += 1
                continue
            } else {
                goes = false
            }
            if goes { mustGo += 1 }
            let label = "\(row.title.prefix(24)) \(Int(start.timeIntervalSince(row.end))) s before the period, \(row.text.count) characters"
            if goes, isHere { tooLittle.append(label) }
            if goes, !isHere, let left = now[row.id], !left.isEmptied { tooLittle.append("changed only: \(label)") }
            if !goes, !isHere { tooMuch.append(label) }
        }
        for row in after.rows where row.start < clicked && row.end >= start && !row.isEmptied {
            tooLittle.append("newly saved from the period: \(row.title.prefix(24))")
        }
        if let name {
            let sizes = parts.map { part in
                "\(part.text.count)\(staysPart(part, among: parts) ? " stays" : " goes")"
            }
            let isReal = parts.count >= 4 && parts.contains { staysPart($0, among: parts) }
                && parts.allSatisfy { $0.end < start }
            KnownHistory.say(
                "\(isReal ? "OWN" : "WRONG not tested,") long window \(name): \(parts.count) parts, characters "
                    + sizes.joined(separator: ", ")
                    + ", last change \(parts.map(\.end).max().map { Int(start.timeIntervalSince($0)) } ?? -1) s before the period"
            )
        }
        KnownHistory.say(
            "\(tooMuch.isEmpty && tooLittle.isEmpty && mustGo >= fewest ? "RIGHT" : "WRONG") own moments, \(minutes) minutes: "
                + "\(mustGo) had to go (at least \(fewest) wanted), \(before.rows.count - mustGo - close) had to stay, "
                + "\(close) too close to call, \(emptied) left as app name and times"
        )
        for (title, list) in [("DELETED TOO MUCH", tooMuch), ("STILL THERE", tooLittle)]
        where !list.isEmpty {
            KnownHistory.say("  \(title) \(list.count): " + list.prefix(10).joined(separator: "; "))
        }
        let goneFilms = before.films.filter { $0.end >= start }
        let keptFilms = before.films.filter { $0.end < start }
        let filesNow = Set(after.films.map(\.file))
        let folder = files.folder
        func isOnDisk(_ film: OwnFilm) -> Bool {
            (try? folder.url(for: film.file)).map {
                FileManager.default.fileExists(atPath: $0.path)
            } == true
        }
        let filmsLeft = goneFilms.filter { filesNow.contains($0.file) || isOnDisk($0) }
        let filmsLost = keptFilms.filter { !filesNow.contains($0.file) || !isOnDisk($0) }
        KnownHistory.say(
            "\(filmsLeft.isEmpty && filmsLost.isEmpty ? "RIGHT" : "WRONG") own saved videos: \(goneFilms.count) had to go, "
                + "\(filmsLeft.count) left, \(keptFilms.count) had to stay, \(filmsLost.count) lost"
        )
        try write(after)
        return clicked
    }

    static func click(_ minutes: Int, _ delegate: AppDelegate) async throws -> (Date, String)? {
        KnownTrial.clicked = nil
        KnownTrial.answers = []
        delegate.handle(.deleteLast(minutes: minutes))
        for _ in 0..<600 where KnownTrial.answers.isEmpty {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard let clicked = KnownTrial.clicked else {
            KnownHistory.say("WRONG delete was never confirmed")
            return nil
        }
        return (clicked, KnownTrial.answers.first ?? "no result within 2 minutes")
    }

    static func checkFilm(_ clicked: Date, _ minutes: Int, _ context: CaptureContext) async throws {
        let database = context.database
        let files = try context.mediaFiles.store()
        let start = clicked.addingTimeInterval(-Double(minutes) * 60)
        let films = try records(database).films
        let across = films.filter { $0.start < clicked && $0.end >= start }
        let later = films.filter { $0.start >= clicked }
        let seen = try await Task.detached {
            try await magentaFrames(database, files, since: start)
        }.value
        let rows = Set(films.map(\.file))
        let known = Set(try KnownHistory.items().flatMap { [$0.video, $0.audio] })
        let loose = MediaSweep.files(under: files.folder.root).map { "media/\($0)" }
            .filter { !known.contains($0) && !rows.contains($0) && $0.hasSuffix(".enc") }
        let isRight = across.isEmpty && seen.magenta == 0 && seen.unread == 0 && loose.isEmpty
            && sawMagenta
        KnownHistory.say(
            "\(isRight && !later.isEmpty && seen.all > 0 ? "RIGHT" : "WRONG") the video being recorded at the click, "
                + "\(Int(-clicked.timeIntervalSinceNow)) s later: \(across.count) videos from the deleted period, "
                + "\(later.count) newer videos, \(seen.all) newer pictures, \(seen.magenta) with the deleted color, "
                + "\(seen.unread) unread, \(loose.count) files without a record"
        )
    }

    static func run(_ hasFix: Bool, _ delegate: AppDelegate, _ context: CaptureContext)
        async throws
    {
        let began = Date()
        func at(_ minutes: Double) -> Date { began.addingTimeInterval(minutes * 60) }
        guard hasFix else {
            try await pages(until: at(17), every: 15)
            guard let clicked = try await delete(15, long: nil, fewest: 20, delegate, context)
            else { return }
            try await pages(until: clicked.addingTimeInterval(400), every: 20)
            try await checkFilm(clicked, 15, context)
            return
        }
        try await pages(until: at(1.5), every: 15)
        let first = Date()
        try await long("one")
        try await pages(until: Date().addingTimeInterval(60), every: 15)
        let second = Date()
        try await long("two")
        let firstDelete = second.addingTimeInterval(330 + 15 * 60)
        try await pages(until: firstDelete.addingTimeInterval(-8), every: 15)
        guard let clicked = try await delete(15, long: "two", fewest: 20, delegate, context)
        else { return }
        try await pages(until: clicked.addingTimeInterval(400), every: 20)
        try await checkFilm(clicked, 15, context)
        paint = .magenta
        let secondDelete = first.addingTimeInterval(330 + 60 * 60)
        try await pages(until: secondDelete.addingTimeInterval(-10), every: 20)
        guard let last = try await delete(60, long: "one", fewest: 20, delegate, context)
        else { return }
        try await pages(until: last.addingTimeInterval(400), every: 20)
        try await checkFilm(last, 60, context)
    }

    static func checkSame(_ context: CaptureContext) async throws {
        let before = try saved()
        let after = try records(context.database)
        let now = Dictionary(after.rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let newest = before.rows.map(\.end).max() ?? .distantPast
        let changed = before.rows.filter { row in
            row.end < newest.addingTimeInterval(-30) ? now[row.id] != row : now[row.id] == nil
        }
        let old = Set(before.rows.map(\.id))
        let back = after.rows.filter { !old.contains($0.id) && $0.start < newest }
        let files = Set(after.films.map(\.file))
        let lost = before.films.filter { !files.contains($0.file) }
        KnownHistory.say(
            "\(changed.isEmpty && back.isEmpty && lost.isEmpty ? "RIGHT" : "WRONG") own history after a restart: "
                + "\(before.rows.count) moments and \(before.films.count) videos before, \(changed.count) changed or gone, "
                + "\(back.count) came back, \(lost.count) videos gone"
        )
        let words = (before.rows + after.rows).flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
            .filter { $0.hasPrefix("ow") && $0.hasSuffix("nq") }
        let kept = Set(words.map(String.init))
        let search = SearchService(database: context.database, engine: nil)
        var found = 0
        for index in 1...400 where !kept.contains(word(index)) {
            let hits = try await search.search(
                SearchRequest(query: word(index), mode: .keyword, kind: .screen)
            ).items
            if !hits.isEmpty { found += 1 }
        }
        KnownHistory.say(
            "\(found == 0 ? "RIGHT" : "WRONG") search after a restart: \(found) deleted pages found, "
                + "\(kept.count) kept pages"
        )
    }
}

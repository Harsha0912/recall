import AppKit
import CryptoKit
import Foundation
import RecallCore
import RecallKit

@testable import RecallAudio
@testable import RecallScreen
@testable import RecallStorage

struct KnownItem: Codable {
    var word: String
    var start: Date
    var end: Date
    var moment: UUID
    var video: String
    var videoHash: String
    var audio: String
    var audioHash: String
    var pinned: Bool
}

struct KnownState: Codable, Equatable {
    var text: Set<String> = []
    var found: Set<String> = []
    var speech: Set<String> = []
    var speechFound: Set<String> = []
    var pictures: Set<String> = []
    var videoFiles: Set<String> = []
    var sounds: Set<String> = []
    var audioFiles: Set<String> = []
    var pins: Set<String> = []

    var kinds: [(String, Set<String>)] {
        [
            ("text", text), ("text search", found), ("speech", speech),
            ("speech search", speechFound), ("pictures", pictures), ("video files", videoFiles),
            ("sound", sounds), ("sound files", audioFiles), ("pins", pins),
        ]
    }
}

enum KnownHistory {
    static let folder = ProcessInfo.processInfo.environment["KNOWN_HISTORY"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    static func say(_ text: String) {
        FileHandle.standardOutput.write(Data("KNOWN \(text)\n".utf8))
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func word(_ index: Int) -> String {
        var rest = index + 26 * 26
        var letters = ""
        while rest > 0 {
            letters = String(UnicodeScalar(UInt8(97 + rest % 26))) + letters
            rest /= 26
        }
        return "zq" + letters + "xv"
    }

    static let ages: [Double] =
        (1...100).map { Double($0) * 60 + 20 }
        + (2...30).map { Double($0) * 3_600 + 600 }
        + (2...120).map { Double($0) * 86_400 + 1_800 }

    static func picture(_ index: Int) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, 640, 384, kCVPixelFormatType_32BGRA, options, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<384 {
            for x in 0..<640 {
                let bit = (index >> (x / 80)) & 1
                let value = UInt8(bit == 1 ? 230 : 25)
                let place = y * row + x * 4
                for channel in 0..<3 { bytes[place + channel] = value }
                bytes[place + 3] = 255
            }
        }
        return buffer
    }

    static func number(in image: CGImage) -> Int? {
        var pixels = [UInt8](repeating: 0, count: 8 * 4 * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress,
                    width: 8,
                    height: 4,
                    bitsPerComponent: 8,
                    bytesPerRow: 32,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 4))
            return true
        }
        guard drawn else { return nil }
        return (0..<8).reduce(0) { $0 | (pixels[32 + $1 * 4] > 128 ? 1 << $1 : 0) }
    }

    static func seed(_ database: RecallDatabase, _ files: EncryptedFileStore) async throws {
        guard let folder else { return }
        let now = Date()
        var items: [KnownItem] = []
        for (index, age) in ages.enumerated().reversed() {
            let start = now.addingTimeInterval(-age)
            let end = start.addingTimeInterval(20)
            let word = word(index)
            let moment = Moment(
                timestamp: start,
                appName: "Known \(index % 5)",
                bundleID: "invalid.known.app\(index % 5)",
                windowTitle: "Page \(word)",
                url: index % 2 == 0 ? "https://known\(index % 7).invalid/\(index)" : nil,
                text: "Made up line about \(word) and nothing else",
                source: .accessibility,
                updatedAt: end
            )
            try database.moments.insert(moment)
            let encoder = try SegmentEncoder(width: 640, height: 384)
            if let buffer = picture(index) {
                for second in stride(from: 0.0, through: 18, by: 6) {
                    try await encoder.append(buffer, at: second)
                }
            }
            let video = try files.write(
                try await encoder.finish(at: 20),
                kind: .video,
                startedAt: start,
                fileExtension: "mp4"
            )
            _ = try database.insertVideo(
                VideoSegment(
                    displayID: 1,
                    file: video,
                    startedAt: start,
                    endedAt: end,
                    bytes: try files.folder.url(for: video).fileSize(),
                    width: 640,
                    height: 384
                ),
                frames: stride(from: 0.0, through: 18, by: 6).map {
                    PendingFrame(
                        capturedAt: start.addingTimeInterval($0),
                        offsetMilliseconds: Int($0 * 1_000)
                    )
                }
            )
            let tone = (0..<320_000).map { sin(Float($0) * Float(200 + index) / 2_546) * 0.3 }
            let audio = try files.write(
                try AACFile.encode(tone),
                kind: .audio,
                startedAt: start,
                fileExtension: "m4a"
            )
            let sound = try database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: audio,
                    startedAt: start,
                    endedAt: end,
                    bytes: try files.folder.url(for: audio).fileSize()
                )
            )
            try database.transcripts.insert(
                TranscriptRecord(
                    audioSegmentID: sound.id,
                    stream: .mic,
                    startedAt: start,
                    endedAt: end,
                    speaker: "me",
                    text: "somebody said \(word) aloud"
                )
            )
            let pinned = index % 3 == 0
            if pinned {
                try database.pins.insert(
                    Pin(
                        time: start.addingTimeInterval(5),
                        app: moment.appName,
                        bundleID: moment.bundleID,
                        title: moment.windowTitle,
                        url: moment.url
                    )
                )
            }
            items.append(
                KnownItem(
                    word: word,
                    start: start,
                    end: end,
                    moment: moment.id,
                    video: video,
                    videoHash: hash(try files.read(video)),
                    audio: audio,
                    audioHash: hash(try files.read(audio)),
                    pinned: pinned
                )
            )
        }
        try JSONEncoder().encode(items)
            .write(to: folder.appendingPathComponent("items.json"), options: .atomic)
        say("made \(items.count) items")
    }

    static func items() throws -> [KnownItem] {
        guard let folder else { return [] }
        return try JSONDecoder().decode(
            [KnownItem].self,
            from: Data(contentsOf: folder.appendingPathComponent("items.json"))
        )
    }

    static func state(_ database: RecallDatabase, _ files: EncryptedFileStore) async throws
        -> KnownState
    {
        var state = KnownState()
        let all = try items()
        let moments = try database.moments.moments(from: .distantPast, to: .distantFuture)
        let texts = Dictionary(moments.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let search = SearchService(database: database, engine: nil)
        let video = Set(
            try database.video.segments(from: .distantPast, to: .distantFuture).map(\.file)
        )
        let frames = Dictionary(
            grouping: try database.video.frames(from: .distantPast, to: .distantFuture),
            by: \.videoSegmentID
        )
        let segments = Dictionary(
            try database.video.segments(from: .distantPast, to: .distantFuture).map {
                ($0.file, $0)
            },
            uniquingKeysWith: { $1 }
        )
        let audio = Set(
            try database.audioSegments.segments(from: .distantPast, to: .distantFuture).map(\.file)
        )
        let speech = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
            .map(\.text)
        let pins = Set(try database.pins.newest(limit: 10_000).map(\.title))
        let reader = FrameReader(database: database, files: files)
        for (index, item) in all.reversed().enumerated() {
            if let saved = texts[item.moment], saved.text.contains(item.word),
                saved.windowTitle.contains(item.word),
                let updated = saved.updatedAt, abs(updated.timeIntervalSince(item.end)) < 0.01
            {
                state.text.insert(item.word)
            }
            for (kind, name) in [(SearchKind.screen, true), (.audio, false)] {
                let hits = try await search.search(
                    SearchRequest(query: item.word, mode: .keyword, kind: kind)
                ).items
                guard !hits.isEmpty else { continue }
                if name {
                    state.found.insert(item.word)
                } else {
                    state.speechFound.insert(item.word)
                }
            }
            if speech.contains(where: { $0.contains(item.word) }) { state.speech.insert(item.word) }
            if pins.contains("Page \(item.word)") { state.pins.insert(item.word) }
            if let bytes = try? files.read(item.video), hash(bytes) == item.videoHash {
                state.videoFiles.insert(item.word)
            }
            if let bytes = try? files.read(item.audio), hash(bytes) == item.audioHash {
                state.audioFiles.insert(item.word)
                if audio.contains(item.audio), (try? AACFile.decode(bytes))?.isEmpty == false {
                    state.sounds.insert(item.word)
                }
            }
            if video.contains(item.video), let id = segments[item.video]?.id,
                let shown = frames[id], shown.count == 4, let last = shown.last,
                let image = try? await reader.image(of: last),
                number(in: image) == index & 255
            {
                state.pictures.insert(item.word)
            }
        }
        return state
    }

    static func check(
        _ name: String,
        _ state: KnownState,
        gone: (KnownItem, String) -> Bool?,
        before: KnownState
    ) throws {
        var tooMuch: [String] = []
        var tooLittle: [String] = []
        var back: [String] = []
        var close = 0
        var wentCount = 0
        for ((kind, now), (_, old)) in zip(state.kinds, before.kinds) {
            for item in try items() where old.contains(item.word) || now.contains(item.word) {
                let here = now.contains(item.word)
                if here, !old.contains(item.word) { back.append("\(kind) \(item.word)") }
                guard let goes = gone(item, kind) else {
                    close += 1
                    continue
                }
                if goes { wentCount += 1 }
                let age = Int(Date().timeIntervalSince(item.start))
                if goes, here { tooLittle.append("\(kind) \(item.word) \(age) s old") }
                if !goes, !here { tooMuch.append("\(kind) \(item.word) \(age) s old") }
            }
        }
        let right = tooMuch.isEmpty && tooLittle.isEmpty && back.isEmpty
        say(
            "\(right ? "RIGHT" : "WRONG") \(name): \(wentCount) should go, left "
                + state.kinds.map { "\($0.0) \($0.1.count)" }.joined(separator: ", ")
                + (close > 0 ? ", \(close) too close to call" : "")
        )
        for (title, list) in [
            ("DELETED TOO MUCH", tooMuch), ("STILL THERE", tooLittle), ("CAME BACK", back),
        ]
        where !list.isEmpty {
            say("  \(title) \(list.count): " + list.prefix(12).joined(separator: "; "))
        }
    }

    static func save(_ state: KnownState) throws {
        guard let folder else { return }
        try JSONEncoder().encode(state)
            .write(to: folder.appendingPathComponent("state.json"), options: .atomic)
    }

    static func saved() throws -> KnownState {
        guard let folder else { return KnownState() }
        return try JSONDecoder().decode(
            KnownState.self,
            from: Data(contentsOf: folder.appendingPathComponent("state.json"))
        )
    }
}

@MainActor
enum KnownTrial {
    static var clicked: Date?
    static var answers: [String] = []
    static var isDeleting: (() -> Bool)?

    static func begin(_ delegate: AppDelegate, _ context: CaptureContext) async throws {
        guard KnownHistory.folder != nil,
            let steps = ProcessInfo.processInfo.environment["KNOWN_STEPS"]
        else { return }
        let files = try context.mediaFiles.store()
        if steps.contains("seed") {
            try await Task.detached {
                try await KnownHistory.seed(context.database, files)
                let state = try await KnownHistory.state(context.database, files)
                try KnownHistory.check(
                    "everything made is there",
                    state,
                    gone: { item, kind in kind == "pins" && !item.pinned ? nil : false },
                    before: allOf(try KnownHistory.items())
                )
                try KnownHistory.save(state)
            }.value
        }
    }

    nonisolated static func allOf(_ items: [KnownItem]) -> KnownState {
        let words = Set(items.map(\.word))
        return KnownState(
            text: words,
            found: words,
            speech: words,
            speechFound: words,
            pictures: words,
            videoFiles: words,
            sounds: words,
            audioFiles: words,
            pins: Set(items.filter(\.pinned).map(\.word))
        )
    }

    static func run(_ delegate: AppDelegate, _ context: CaptureContext) {
        guard KnownHistory.folder != nil,
            let steps = ProcessInfo.processInfo.environment["KNOWN_STEPS"]
        else { return }
        let timer = Timer(timeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated { answer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        Task {
            do {
                try await Task.sleep(for: .seconds(20))
                for step in steps.split(separator: ",").map(String.init) {
                    try await perform(step, delegate, context)
                }
            } catch {
                KnownHistory.say("FAILED \(error)")
            }
            KnownHistory.say("STEPS DONE")
            fflush(stdout)
            RunLoopCall.soon { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
    }

    static func answer() {
        guard let window = NSApp.modalWindow, let content = window.contentView else { return }
        var buttons: [NSButton] = []
        var words: [String] = []
        func look(_ view: NSView) {
            if let button = view as? NSButton { buttons.append(button) }
            if let field = view as? NSTextField, !field.stringValue.isEmpty {
                words.append(field.stringValue)
            }
            view.subviews.forEach(look)
        }
        look(content)
        if let delete = buttons.first(where: { $0.title == "Delete" }) {
            clicked = Date()
            delete.performClick(nil)
        } else if let fine = buttons.first(where: { $0.title == "OK" }) {
            answers.append(words.joined(separator: " | "))
            fine.performClick(nil)
        }
    }

    static func perform(_ step: String, _ delegate: AppDelegate, _ context: CaptureContext)
        async throws
    {
        let database = context.database
        let files = try context.mediaFiles.store()
        let parts = step.split(separator: ":").map(String.init)
        if ["same", "limits", "budget", "textbudget"].contains(parts[0]) {
            for _ in 0..<600 where delegate.isRetentionRunning {
                try await Task.sleep(for: .milliseconds(500))
            }
            if delegate.isRetentionRunning { KnownHistory.say("WRONG cleanup still running") }
        }
        switch parts[0] {
        case "seed": return
        case "own":
            try await KnownOwn.run(parts.count > 1, delegate, context)
        case "ownsame":
            try await KnownOwn.checkSame(context)
        case "text":
            let folder = context.dataDirectory
            try await Task.detached { try KnownFull.seed(database, files, folder) }.value
        case "textbudget":
            let folder = context.dataDirectory
            try await Task.detached { try await KnownFull.check(database, files, folder) }.value
        case "textsame":
            try await Task.detached { try KnownFull.checkSame(database) }.value
        case "wait":
            guard let seconds = Int(parts[1]) else { return }
            try await Task.sleep(for: .seconds(seconds))
        case "live":
            let rows = try liveRows(database)
            let isWanted = parts.count > 1
            KnownHistory.say(
                "\(isWanted && rows.isEmpty ? "WRONG " : "")LIVE recorded by the app itself: \(rows.count) screens, "
                    + "\(try liveVideo(database, files).count) videos"
            )
            let state = delegate.controller.state
            KnownHistory.say(
                "RECORDING \(state.phase), menu \(state.menuStatus), "
                    + "may read \(AXIsProcessTrusted()), "
                    + "may film \(CGPreflightScreenCaptureAccess()): "
                    + state.sourceLines.map { String($0.prefix(90)) }.joined(separator: " / ")
            )
        case "open":
            delegate.handle(.openRecentReplay)
            try await Task.sleep(for: .seconds(8))
            KnownHistory.say(
                "OPEN timeline \(delegate.searchPanel.model?.timeline != nil), "
                    + "window \(delegate.searchPanel.window?.isVisible == true)"
            )
        case "delete":
            guard let minutes = Int(parts[1]) else { return }
            let before = try KnownHistory.saved()
            let liveBefore = try liveRows(database)
            clicked = nil
            answers = []
            delegate.handle(.deleteLast(minutes: minutes))
            for _ in 0..<600 where answers.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
            guard let clicked else { return KnownHistory.say("WRONG delete was never confirmed") }
            KnownHistory.say("RESULT \(answers.first ?? "no result within 2 minutes")")
            KnownHistory.say("PANEL OPEN AFTER \(delegate.searchPanel.window?.isVisible == true)")
            let state = try await Task.detached {
                try await KnownHistory.state(database, files)
            }.value
            let start = clicked.addingTimeInterval(-Double(minutes) * 60)
            if !(try KnownHistory.items().contains {
                before.text.contains($0.word) && $0.end >= start
            }) {
                KnownHistory.say("WRONG nothing made up was left to delete, so this proves nothing")
            }
            try KnownHistory.check(
                "delete the last \(minutes) minutes",
                state,
                gone: { item, kind in
                    if kind == "pins" {
                        let time = item.start.addingTimeInterval(5)
                        return abs(time.timeIntervalSince(start)) < 3 ? nil : time >= start
                    }
                    let edge = item.end.timeIntervalSince(start)
                    return abs(edge) < 3 ? nil : edge >= 0
                },
                before: before
            )
            let liveAfter = Set(try liveRows(database).map(\.id))
            let kept = liveBefore.filter {
                liveAfter.contains($0.id) && ($0.updatedAt ?? $0.timestamp) >= start
                    && $0.timestamp < clicked
            }
            KnownHistory.say(
                "\(kept.isEmpty ? "RIGHT" : "WRONG") the app's own recordings from that time: "
                    + "\(kept.count) of \(liveBefore.count) left"
            )
            try KnownHistory.save(state)
        case "same":
            let state = try await Task.detached {
                try await KnownHistory.state(database, files)
            }.value
            try KnownHistory.check(
                "nothing changed after a restart",
                state,
                gone: { _, _ in false },
                before: try KnownHistory.saved()
            )
            try KnownHistory.save(state)
        case "limits":
            let before = try KnownHistory.saved()
            guard let video = Double(parts[1]), let audio = Double(parts[2]),
                let text = Double(parts[3])
            else { return }
            let now = Date()
            let state = try await Task.detached {
                try await KnownHistory.state(database, files)
            }.value
            try KnownHistory.check(
                "time limits: video \(parts[1]), sound \(parts[2]), text \(parts[3]) days",
                state,
                gone: { item, kind in
                    let days =
                        switch kind {
                        case "pictures", "video files": video
                        case "sound", "sound files": audio
                        default: text
                        }
                    let edge = now.addingTimeInterval(-days * 86_400).timeIntervalSince(item.end)
                    return abs(edge) < 300 ? nil : edge > 0
                },
                before: before
            )
            try KnownHistory.save(state)
        case "budget":
            let before = try KnownHistory.saved()
            let state = try await Task.detached {
                try await KnownHistory.state(database, files)
            }.value
            let day = Date().addingTimeInterval(-86_400 - 300)
            let all = try KnownHistory.items()
            for (kind, old, new) in zip(before.kinds, state.kinds).map({ ($0.0, $0.1, $1.1) }) {
                let lost = all.filter { old.contains($0.word) && !new.contains($0.word) }
                let left = all.filter { new.contains($0.word) }
                let newest = lost.map(\.end).max() ?? .distantPast
                let oldestLeft = left.map(\.start).min() ?? .distantFuture
                let right = newest < day.addingTimeInterval(600) && newest <= oldestLeft
                KnownHistory.say(
                    "\(right ? "RIGHT" : "WRONG") storage limit, \(kind): \(lost.count) went, "
                        + "\(left.count) left, newest gone "
                        + "\(lost.isEmpty ? "none" : "\(Int(-newest.timeIntervalSinceNow / 3_600)) h old")"
                )
            }
            try KnownHistory.save(state)
        case "fill":
            var block = Data(count: 100_000_000)
            block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            for age in 1...12 {
                let start = Date().addingTimeInterval(-Double(age) * 2.5 * 86_400 - 9_000)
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
            KnownHistory.say("filled 1.2 GB")
        case "files":
            let known = Set(try KnownHistory.items().flatMap { [$0.video, $0.audio] })
            let onDisk = MediaSweep.files(under: files.folder.root).map { "media/\($0)" }
            let rows = try database.mediaFilePaths()
            let loose = onDisk.filter { known.contains($0) && !rows.contains($0) }
            let missing = rows.filter { known.contains($0) && !onDisk.contains($0) }
            let playback = MediaSweep.files(
                under: EncryptedFileStore.playbackFolder(for: context.dataDirectory)
            )
            KnownHistory.say(
                "\(loose.isEmpty && missing.isEmpty ? "RIGHT" : "WRONG") files: "
                    + "\(loose.count) without a record, \(missing.count) records without a file, "
                    + "\(playback.count) opened copies"
            )
        default: KnownHistory.say("UNKNOWN STEP \(step)")
        }
    }

    static func liveRows(_ database: RecallDatabase) throws -> [Moment] {
        try database.moments.moments(from: .distantPast, to: .distantFuture)
            .filter { !$0.bundleID.hasPrefix("invalid.known.") }
    }

    static func liveVideo(_ database: RecallDatabase, _ files: EncryptedFileStore) throws
        -> [VideoSegment]
    {
        let known = Set(try KnownHistory.items().map(\.video))
        return try database.video.segments(from: .distantPast, to: .distantFuture)
            .filter { !known.contains($0.file) }
    }
}

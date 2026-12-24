import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct FillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fill")

    @OptionGroup var data: DataOptions
    @Argument var count: Int
    @Argument var from: Double
    @Argument var to: Double

    func run() throws {
        let directory = data.directory
        try TestHooksGate.check(directory)
        guard let database = try RecallDatabase.openExisting(in: directory) else {
            throw ValidationError("No history yet.")
        }
        let words = [
            "plan", "garden", "budget", "supplier", "delivery", "office", "travel", "repair",
            "contract", "design", "launch", "meeting", "invoice", "survey", "hotel", "training",
            "schedule", "customer", "report", "price",
        ]
        let apps = [
            ("Notes", "com.apple.Notes"), ("Terminal", "com.apple.Terminal"),
            ("Mail", "com.apple.mail"), ("Preview", "com.apple.Preview"),
        ]
        var seed = UInt64(from)
        func next(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(limit))
        }
        for index in 0..<count {
            let app = apps[(index / 9) % apps.count]
            let lines = (0..<34).map { _ in
                (0..<9).map { _ in words[next(words.count)] + "\(next(400))" }.joined(separator: " ")
            }
            try database.moments.insert(
                Moment(
                    timestamp: Date(
                        timeIntervalSince1970: from + (to - from) * Double(index) / Double(count)
                    ),
                    appName: app.0,
                    bundleID: app.1,
                    windowTitle: "\(words[next(20)]) \(words[next(20)]) \(index)",
                    url: nil,
                    text: lines.joined(separator: "\n"),
                    source: .accessibility
                )
            )
        }
        print("FILLED \(count)")
    }
}

struct SoundCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "sound")

    @OptionGroup var data: DataOptions
    @Argument var from: Double
    @Argument var to: Double

    func run() throws {
        let directory = data.directory
        try TestHooksGate.check(directory)
        guard let database = try RecallDatabase.openExisting(in: directory) else {
            throw ValidationError("No history yet.")
        }
        let clips = try database.audioSegments.segments(
            from: Date(timeIntervalSince1970: from),
            to: Date(timeIntervalSince1970: to)
        )
        for clip in clips {
            print(
                "CLIP \(clip.stream.rawValue) \(clip.startedAt.timeIntervalSince1970) "
                    + "\(clip.endedAt.timeIntervalSince1970)"
            )
        }
        let words = try database.transcripts.segments(
            from: Date(timeIntervalSince1970: from),
            to: Date(timeIntervalSince1970: to)
        )
        for one in words {
            print("WORDS \(one.stream.rawValue) \(one.startedAt.timeIntervalSince1970) \(one.text)")
        }
        print("CLIPS \(clips.count)")
    }
}

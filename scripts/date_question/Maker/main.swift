import Foundation
import RecallCore

@testable import RecallStorage

struct MadeUpKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

let folder = URL(fileURLWithPath: CommandLine.arguments[2])
let day: TimeInterval = 86_400
let database = try RecallDatabase.open(in: folder, keyStore: MadeUpKeys())
let border = Date().addingTimeInterval(-29 * day)

if CommandLine.arguments[1] == "make" {
    let files = try EncryptedFileStore(
        dataDirectory: folder, key: MadeUpKeys().readKey(named: .media)!,
        playbackFolder: folder.appendingPathComponent("made-playback")
    )
    for age in stride(from: 30.0, through: 120, by: 5) {
        let at = Date().addingTimeInterval(-age * day)
        try database.moments.insert(
            Moment(
                timestamp: at, appName: "Notes", bundleID: "test.Notes", windowTitle: "Made up",
                text: "Made-up text from \(Int(age)) days ago", source: .accessibility
            )
        )
        let sound = try files.write(Data(repeating: 1, count: 4_000), kind: .audio, startedAt: at, fileExtension: "m4a")
        try database.audioSegments.insert(
            AudioSegment(stream: .mic, file: sound, startedAt: at, endedAt: at.addingTimeInterval(60), bytes: 4_000)
        )
        let video = try files.write(Data(repeating: 2, count: 300_000), kind: .video, startedAt: at, fileExtension: "mp4")
        _ = try database.video.insertSegment(
            VideoSegment(displayID: 1, file: video, startedAt: at, endedAt: at.addingTimeInterval(60), bytes: 300_000, width: 1_920, height: 1_080)
        )
        for file in [sound, video] {
            try FileManager.default.setAttributes([.creationDate: at, .modificationDate: at], ofItemAtPath: folder.appendingPathComponent(file).path)
        }
    }
    try FileManager.default.setAttributes(
        [.creationDate: Date().addingTimeInterval(-200 * day)],
        ofItemAtPath: folder.appendingPathComponent(RecallDatabase.fileName).path
    )
    print("MADE")
} else {
    let video = try database.video.segments(from: .distantPast, to: border)
    let sound = try database.audioSegments.segments(from: .distantPast, to: border)
    let text = try database.moments.moments(from: .distantPast, to: border)
    let present = (video.map(\.file) + sound.map(\.file)).count {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
    }
    let newer = try database.moments.moments(from: border, to: .distantFuture).count
    print(video.count, sound.count, text.count, present, newer)
}

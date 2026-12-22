import CryptoKit
import Foundation
import RecallCore
import RecallKeychain
import RecallKit

@testable import RecallStorage

struct Row: Codable {
    var at: Double
    var end: Double
    var hash: String
    var file: String?
}

struct Listing: Codable {
    var error: String?
    var moments: [String: Row] = [:]
    var audio: [String: Row] = [:]
    var video: [String: Row] = [:]
    var transcripts: [String: Row] = [:]
    var unreadable: [String] = []
    var unlisted: [String] = []
    var check = ""
    var pages = ""
}

func short(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
}

func list(_ folder: URL, files checksFiles: Bool) -> Listing {
    var found = Listing()
    do {
        guard let database = try RecallDatabase.openExisting(in: folder) else {
            found.error = "no database"
            return found
        }
        for one in try database.moments.moments(from: .distantPast, to: .distantFuture) {
            found.moments[one.id.uuidString] = Row(
                at: one.timestamp.timeIntervalSince1970,
                end: (one.updatedAt ?? one.timestamp).timeIntervalSince1970,
                hash: short(one.text)
            )
        }
        for one in try database.audioSegments.segments(from: .distantPast, to: .distantFuture) {
            found.audio[one.file] = Row(
                at: one.startedAt.timeIntervalSince1970,
                end: one.endedAt.timeIntervalSince1970,
                hash: "\(one.bytes)",
                file: one.file
            )
        }
        for one in try database.video.segments(from: .distantPast, to: .distantFuture) {
            let frames = try database.video.frames(from: one.startedAt, to: one.endedAt)
            found.video[one.file] = Row(
                at: one.startedAt.timeIntervalSince1970,
                end: one.endedAt.timeIntervalSince1970,
                hash: "\(one.bytes)-\(frames.count(where: { $0.videoSegmentID == one.id }))",
                file: one.file
            )
        }
        for one in try database.transcripts.segments(from: .distantPast, to: .distantFuture) {
            found.transcripts["\(one.id ?? -1)"] = Row(
                at: one.startedAt.timeIntervalSince1970,
                end: one.endedAt.timeIntervalSince1970,
                hash: short(one.text)
            )
        }
        let check = try database.database.prepare("PRAGMA integrity_check(3)")
        while try check.step() { found.check += (check.string(at: 0) ?? "") + ";" }
        let pages = try database.database.prepare("PRAGMA cipher_integrity_check")
        var damaged = 0
        while try pages.step() { damaged += 1 }
        found.pages = damaged == 0 ? "ok" : "\(damaged) damaged"
        guard checksFiles else { return found }
        let store = try EncryptedFileStore.open(in: folder, keyStore: KeychainKeyStore())
        let known = Set(found.audio.keys).union(found.video.keys)
        for file in known {
            do {
                try store.forEachChunk(of: file) { _ in }
            } catch {
                found.unreadable.append("\(file): \(error)")
            }
        }
        let media = MediaFolder(dataDirectory: folder)
        found.unlisted = MediaSweep.files(under: media.root).map { "media/\($0)" }
            .filter { !known.contains($0) }
    } catch {
        found.error = "\(error)"
    }
    return found
}

func seed(_ folder: URL, _ count: Int) throws {
    guard let database = try RecallDatabase.openExisting(in: folder) else { exit(4) }
    let words = (0..<4_000).map { "seed\($0 * 7_919 % 9_973)" }
    let now = Date()
    let apps = [
        ("Notes", "com.apple.Notes"), ("Safari", "com.apple.Safari"), ("Mail", "com.apple.mail"),
    ]
    for base in stride(from: 0, to: count, by: 500) {
        try database.inTransaction {
            for index in base..<min(base + 500, count) {
                let text = (0..<220).map { words[(index * 31 + $0 * $0) % words.count] }
                let app = apps[index / 40 % apps.count]
                try database.moments.insert(
                    Moment(
                        timestamp: now - 86_400 - Double(count - index) * 20,
                        appName: app.0,
                        bundleID: app.1,
                        windowTitle: "Seeded page \(index / 5)",
                        text: text.joined(separator: " "),
                        source: .accessibility
                    )
                )
            }
        }
    }
    print(
        "SEEDED \(count) in \(Int(Date().timeIntervalSince(now))) s, now \(try database.moments.count())"
    )
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, KeychainKeyStore.defaultService != KeychainKeyStore.standardService,
    ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1"
else {
    print("Only for cloud Macs, with its own Keychain service.")
    exit(3)
}
let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
switch arguments[1] {
case "list":
    let found = list(folder, files: arguments.count > 4 && arguments[4] == "files")
    try JSONEncoder().encode(found).write(to: URL(fileURLWithPath: arguments[3]))
case "seed":
    try seed(folder, Int(arguments[3]) ?? 0)
default:
    exit(2)
}

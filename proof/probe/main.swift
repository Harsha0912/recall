import Foundation
import RecallCore
import RecallKit

@testable import RecallStorage

let root = URL(fileURLWithPath: CommandLine.arguments[2])
let folder = root.appendingPathComponent("data")
let keys = root.appendingPathComponent("keys")
let nowFile = root.appendingPathComponent("now")
let store = FileKeyStore(folder: keys, pauseAfterMissingRead: 0, overwrites: false)
var failures = 0

@MainActor func check(_ what: String, _ passed: Bool, _ detail: String = "") {
    if !passed { failures += 1 }
    print("\(passed ? "PASS" : "FAIL") \(what)\(detail.isEmpty ? "" : " (\(detail))")")
}

func integrity(_ database: RecallDatabase) throws -> String {
    let row = try database.database.prepare("PRAGMA integrity_check")
    return try row.step() ? row.string(at: 0) ?? "" : "no answer"
}

func speech(_ text: String, at start: Date) -> TranscriptRecord {
    TranscriptRecord(stream: .mic, startedAt: start, endedAt: start + 4, text: text)
}

func moment(_ text: String, at time: Date) -> Moment {
    Moment(
        timestamp: time,
        appName: "Editor",
        bundleID: "com.example.editor",
        windowTitle: "Generated",
        text: text,
        source: .accessibility
    )
}

func spoken(_ database: RecallDatabase) throws -> [String] {
    try database.transcripts.segments(from: .distantPast, to: .distantFuture).map(\.text)
}

func seen(_ database: RecallDatabase) throws -> [String] {
    try database.moments.moments(from: .distantPast, to: .distantFuture).map(\.text)
}

@MainActor func deleteLastHour(_ database: RecallDatabase) throws -> DeletionReport {
    try RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
        .deleteLast(minutes: 60)
}

@MainActor func cleanUp(_ database: RecallDatabase) throws -> RetentionReport {
    try RetentionJob(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90)
    ).run()
}

@MainActor func readNow() throws -> Date {
    let text = try String(contentsOf: nowFile, encoding: .utf8)
    return Date(timeIntervalSince1970: Double(text) ?? 0)
}

@MainActor func useOlderVersion() throws {
    let database = try RecallDatabase.open(in: folder, keyStore: store)
    check("older Recall opens the history", true)
    check("schema is 10 in older Recall", try database.schemaVersion() == 10)
    check("older Recall sees the whole history", try spoken(database).count == 3)
    let now = Date()
    try database.moments.insert(moment("written by older", at: now - 120))
    try database.transcripts.insert(speech("said to older", at: now - 100))
    check("older Recall records", try seen(database).contains("written by older"))
    let deleted = try deleteLastHour(database)
    check("older Delete Recent finishes", deleted.records.purged && !deleted.hasFailures)
    check(
        "older Delete Recent removes only the last hour",
        try Set(spoken(database)) == ["old call words", "week old words"]
            && seen(database).isEmpty
    )
    let cleaned = try cleanUp(database)
    check(
        "older 90-day cleanup removes only old text",
        try spoken(database) == ["week old words"] && cleaned.fileErrors.isEmpty
    )
    try database.database.execute("VACUUM")
    check("older Recall rewrites the file", try integrity(database) == "ok")
    try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    try DatabaseUpgrade().makeBackup(of: url)
    let copies = DatabaseUpgrade.backups(in: folder)
    check("older Recall makes a database copy", copies.count == 1)
    if let copy = copies.first {
        let key = try store.readKey(named: .database) ?? Data()
        let opened = try Database(url: folder.appendingPathComponent(copy.name), key: key)
        check(
            "the copy opens and still holds the notes table",
            try Schema.version(of: opened) == 10 && Schema.hasTable("meeting_notes", in: opened)
        )
    }
    try database.moments.insert(moment("after the copy", at: Date() - 7_200))
}

setvbuf(stdout, nil, _IONBF, 0)
do {
    switch CommandLine.arguments[1] {
    case "save":
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try "\(Date().timeIntervalSince1970)".write(to: nowFile, atomically: true, encoding: .utf8)
        try saveNotes(now: readNow())
    case "older": try useOlderVersion()
    case "check": try checkNotes(now: readNow())
    default: check("a known step", false)
    }
} catch {
    check("step \(CommandLine.arguments[1]) finishes", false, "\(error)")
}
print("STEP \(CommandLine.arguments[1]) FAILURES \(failures)")
exit(failures == 0 ? 0 : 1)

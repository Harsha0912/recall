import Foundation
import RecallCore

@testable import RecallStorage

enum Marks {
    static func word(_ slot: Int) -> String {
        let parts = (0..<8).map { PerfText.syllables[(slot >> (4 * (7 - $0))) & 15] }
        return "note " + parts[0..<4].joined() + " " + parts[4..<8].joined()
    }
}

func value(_ database: RecallDatabase, _ sql: String) throws -> [String] {
    let statement = try database.database.prepare(sql)
    guard try statement.step() else { return [] }
    return [statement.string(at: 0) ?? ""]
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else { exit(2) }
let folder = URL(fileURLWithPath: arguments[2])
setbuf(stdout, nil)
switch arguments[1] {
case "gen":
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try PerfHistory.generate(in: folder, days: Int(arguments[3])!, perDay: Int(arguments[4])!, live: 0)
case "check":
    let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
    let from = Int(arguments[3])! / 5 + 1, to = Int(arguments[4])! / 5 - 1
    let statement = try database.database.prepare(
        """
        SELECT t.text FROM moment_texts AS t JOIN moments AS m ON m.rowid = t.moment_rowid
        WHERE coalesce(m.updated_at, m.timestamp) >= ?
        """
    )
    try statement.bind(Date(timeIntervalSince1970: Double(from * 5 - 120)), at: 1)
    var text = ""
    var rows = 0
    while try statement.step() {
        text += (statement.string(at: 0) ?? "") + "\n"
        rows += 1
    }
    var gaps: [(Int, Int)] = []
    var missing = 0
    for slot in from...max(from, to) where !text.contains(Marks.word(slot)) {
        missing += 1
        if let last = gaps.last, last.1 == slot - 1 { gaps[gaps.count - 1].1 = slot } else { gaps.append((slot, slot)) }
    }
    print("LINES SEEN \(text.components(separatedBy: "note ").count - 1)")
    print("CHECK whole \(try value(database, "PRAGMA quick_check").first ?? "?") all \(try database.moments.count()) new rows \(rows) lines \(max(from, to) - from + 1) missing \(missing)")
    for gap in gaps.prefix(40) { print("  GAP \(gap.0 * 5) to \(gap.1 * 5 + 5)") }
    print("  VIDEO new \(try value(database, "SELECT count(*) || ' clips, ' || coalesce(sum(bytes), 0) || ' bytes' FROM video_segments WHERE file NOT LIKE 'media/video/x/%'").first ?? "?")")
default:
    exit(2)
}

import Foundation
import RecallCore
import RecallKeychain
import RecallStorage

setvbuf(stdout, nil, _IOLBF, 0)
let environment = ProcessInfo.processInfo.environment
guard environment["RECALL_CLOUD_JOB"] == "1", KeychainKeyStore.defaultService != KeychainKeyStore.standardService,
    CommandLine.arguments.count == 3, let count = Int(CommandLine.arguments[2])
else {
    print("Only for cloud Macs, with a made-up Keychain service.")
    exit(3)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
struct Maker {
    let words: [String]
    var state: UInt64 = 11

    mutating func pick(_ limit: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(limit))
    }

    mutating func sentence(_ length: Int) -> String {
        var parts: [String] = []
        for _ in 0..<length {
            let word = words[pick(words.count)]
            parts.append(pick(6) == 0 ? word + String(pick(900)) : word)
        }
        return parts.joined(separator: " ")
    }

    mutating func page(_ pool: [String]) -> String {
        let first = pick(pool.count)
        var lines = (0..<16).map { pool[(first + $0) % pool.count] }
        lines.append(sentence(12))
        return lines.joined(separator: "\n")
    }
}

var maker = Maker(words: "the and of review budget meeting notes quarter plan draft update status ticket invoice design chart report launch week travel garden supplier price office training repair window letter bridge harbor lantern copper orchard".split(separator: " ").map(String.init))
let apps = [("Editor", "test.example.editor"), ("Reader", "test.example.reader"), ("Chat", "test.example.chat"), ("Terminal", "test.example.shell")]
var pool: [String] = []
for _ in 0..<4_000 { pool.append(maker.sentence(12)) }
let database = try RecallDatabase.open(in: folder, keyStore: KeychainKeyStore())
let begin = Date()
let days = 80.0 * 86_400
var made = 0
var told = 0
while made < count, Date().timeIntervalSince(begin) < 1_200 {
    try autoreleasepool {
        try database.inTransaction {
            for _ in 0..<min(500, count - made) {
                let at = begin.addingTimeInterval(-days + Double(made) / Double(count) * (days - 3_600))
                let app = apps[(made / 40) % apps.count]
                try database.moments.insert(
                    Moment(
                        timestamp: at, appName: app.0, bundleID: app.1, windowTitle: "Old \(app.0) \(made / 10)",
                        text: maker.page(pool), source: .accessibility, updatedAt: at.addingTimeInterval(20)
                    )
                )
                if made % 10 < 3 {
                    try database.transcripts.insert(
                        TranscriptRecord(stream: .mic, startedAt: at, endedAt: at.addingTimeInterval(8), speaker: "You", text: maker.sentence(18))
                    )
                }
                made += 1
            }
        }
    }
    if made / 10_000 > told {
        told = made / 10_000
        print("MADE \(made) in \(Int(Date().timeIntervalSince(begin))) s")
    }
}
print("SEEDED \(try database.moments.count()) screens in \(Int(Date().timeIntervalSince(begin))) s")

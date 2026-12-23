import Foundation
import RecallCore

@testable import RecallStorage

let planted: [(phrase: String, days: Double)] = [
    ("marigold lantern", 0.02), ("cobalt teapot", 2), ("walnut ladder", 6), ("granite parasol", 10),
    ("velvet compass", 25), ("harbor violin", 80), ("saffron bicycle", 100),
    ("copper sparrow", 200), ("ivory trombone", 300), ("juniper kettle", 350),
]

func readMarks(in folder: URL, zero: Double) throws {
    let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
    let start = Date(timeIntervalSince1970: zero)
    func at(_ date: Date) -> Double { (date.timeIntervalSince(start) * 10).rounded() / 10 }
    var marks = Set<Int>()
    var texts: [Double] = []
    for moment in try database.moments.moments(from: start, to: .distantFuture) {
        let found = moment.text.matches(of: /Screen mark (\d+)/).compactMap { Int($0.output.1) }
        if !found.isEmpty { texts.append(at(moment.timestamp)) }
        marks.formUnion(found)
    }
    let frames = try database.video.frames(from: start, to: .distantFuture).map { at($0.capturedAt) }
    let sounds = try database.audioSegments.segments(from: start, to: .distantFuture)
        .map { "\($0.stream.rawValue) \(at($0.startedAt)) to \(at($0.endedAt))" }
    let words = try database.transcripts.segments(from: start, to: .distantFuture)
        .sorted { $0.startedAt < $1.startedAt }
        .map { "\(at($0.startedAt)): \($0.text.prefix(160))" }
    print("SAVED marks \(marks.sorted())")
    print("SAVED text pages \(texts.sorted().prefix(6))")
    print("SAVED pictures \(frames.count) \(frames.sorted().prefix(16))")
    print("SAVED sound \(sounds.prefix(8))")
    print("SAVED words \(words.prefix(6))")
}

setbuf(stdout, nil)
let arguments = CommandLine.arguments
guard arguments.count == 4, ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was written.")
    exit(3)
}
let folder = URL(fileURLWithPath: arguments[1])
if arguments[2] == "marks" {
    try readMarks(in: folder, zero: Double(arguments[3])!)
    exit(0)
}
let days = Int(arguments[2])!
try PerfHistory.generate(in: folder, days: days, perDay: Int(arguments[3])!, live: 400)
let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
for (phrase, age) in planted {
    let at = min(age, Double(days) * (0.4 + age / 700))
    try database.moments.insert(
        Moment(
            timestamp: Date().addingTimeInterval(-at * 86_400),
            appName: "Notes",
            bundleID: "test.Notes",
            windowTitle: "The \(phrase) page",
            text: "A made-up note about the \(phrase).\nIt was written once and never again.",
            source: .accessibility
        )
    )
    print("PLANTED \(phrase) \(String(format: "%.2f", at)) days ago")
}

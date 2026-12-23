import Foundation
import RecallCore

@testable import RecallStorage

let planted: [(phrase: String, days: Double)] = [
    ("marigold lantern", 0.02), ("cobalt teapot", 2), ("walnut ladder", 6), ("granite parasol", 10),
    ("velvet compass", 25), ("harbor violin", 80), ("saffron bicycle", 100),
    ("copper sparrow", 200), ("ivory trombone", 300), ("juniper kettle", 350),
]

setbuf(stdout, nil)
let arguments = CommandLine.arguments
guard arguments.count == 4, ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was written.")
    exit(3)
}
let folder = URL(fileURLWithPath: arguments[1])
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

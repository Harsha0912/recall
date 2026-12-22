import Foundation
import RecallCore
import RecallStorage

struct TestKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", CommandLine.arguments.count == 3 else {
    print("Only for cloud Macs. Nothing was read.")
    exit(3)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let wanted = CommandLine.arguments[2]
let database = try RecallDatabase.open(in: folder, keyStore: TestKeys())
let files = LazyMediaFiles(dataDirectory: folder, keyStore: TestKeys())
let reader = CoverageReader(database: database, files: files)
let frames = try database.video.frames(from: .distantPast, to: .distantFuture)
var counts: [String: [String: Int]] = [:]
for frame in frames {
    var title = "no window"
    if let row = frame.momentRowID, let moment = try database.moments.moments(rowIDs: [row])[row] {
        title = moment.appName == "Recall" ? "Recall" : moment.windowTitle
    }
    let kind: String
    switch try reader.origin(of: frame) {
    case .kept(let evidence):
        if let apps = evidence.apps {
            kind = apps.bundleIDs.contains(wanted) ? "list with test app" : "list without test app"
        } else {
            kind = "no list"
        }
    case .unknown(let reason): kind = "unknown \(reason)"
    default: kind = "other"
    }
    counts[title, default: [:]][kind, default: 0] += 1
    print("LISTFRAME \(Int(frame.capturedAt.timeIntervalSince1970)) \(title) | \(kind)")
}
for (title, kinds) in counts.sorted(by: { $0.key < $1.key }) {
    print("LISTCOUNT \(title): " + kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
}

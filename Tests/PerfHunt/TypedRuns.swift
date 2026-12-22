import CryptoKit
import Foundation
import RecallCore

@testable import RecallStorage

enum TypedRuns {
    static func addCopies(_ path: String, count: Int) throws {
        let database = try PrefixRuns.open(URL(fileURLWithPath: path))
        let newest = try PerfHistory.newest(database)
        for index in 0..<count {
            try database.moments.insert(
                Moment(
                    timestamp: newest.addingTimeInterval(Double(index + 1)), appName: "Reader",
                    bundleID: "test.example.reader", windowTitle: "Same page",
                    text: "qwertzone status page with nothing new on it", source: .accessibility
                )
            )
        }
        say("copies \(count)")
    }

    static func run(_ path: String, label: String, limits: [Int]) throws {
        let database = try PrefixRuns.open(URL(fileURLWithPath: path))
        var asks = try OnceRuns.asks(database)
        asks.append(OnceRuns.Ask(name: "copies", query: "qwertz*"))
        asks.append(OnceRuns.Ask(name: "copies-and-start", query: "status qwertz*"))
        asks.append(OnceRuns.Ask(name: "nothing", query: "zzqqxxyy*"))
        for limit in limits {
            for ask in asks {
                var times: [Double] = []
                var digest = ""
                var steady = true
                var found = 0
                for round in 0..<6 {
                    let start = Date()
                    let rows = try OnceRuns.now(database, ask, limit: limit)
                    let took = Date().timeIntervalSince(start) * 1_000
                    if round > 0 { times.append(took) }
                    let hash = SHA256.hash(data: Data(rows.joined(separator: "\u{1}").utf8))
                    let mark = hash.prefix(6).map { String(format: "%02x", $0) }.joined()
                    if round > 0, mark != digest { steady = false }
                    digest = mark
                    found = rows.count
                }
                say(
                    "typed \(label) \(limit) \(ask.name) \(found) \(digest)\(steady ? "" : "-UNSTEADY") "
                        + f(times.sorted()[2], 1)
                )
            }
        }
    }
}

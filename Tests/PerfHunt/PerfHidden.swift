import Foundation
import RecallCore
@testable import RecallKit
import RecallServer

@testable import RecallStorage

struct PerfHidden {
    let folder: URL
    let database: RecallDatabase

    init(_ folder: URL) throws {
        self.folder = folder
        database = try Perf.open(folder)
    }

    private struct Rules {
        let filter: ShareFilter
        let from: Date
        let to: Date

        init(last: Date) {
            from = last.addingTimeInterval(-10 * 86_400)
            to = last.addingTimeInterval(-3_600)
            filter = ShareFilter(
                bundleIDs: ["test.Slack", "test.Mail"],
                hosts: ["example.test"],
                intervals: [AppHideInterval(bundleID: "test.Notes", start: from, end: to)]
            )
        }

        func hides(app: String?, url: String?, at: Date) -> Bool {
            app == "Slack" || app == "Mail" || url?.contains("example.test") == true
                || (app == "Notes" && at >= from && at < to)
        }
    }

    func run() async throws {
        let words = PerfText.words
        let starts = ["ka", "lo", "mi", "ra", "te", "vo", "sh", "br"]
        let kinds: [(String, [String])] = [
            ("common words", (0..<12).map { words[$0 * 3] }),
            ("less common words", (0..<12).map { words[300 + $0 * 41] }),
            ("rare words", (0..<8).map { words[9_000 + $0 * 911] }),
            ("two words", (0..<12).map { "\(words[$0 * 3]) \(words[40 + $0 * 5])" }),
            ("two letters", starts),
            ("unfinished words", starts.map { $0 + "*" } + (0..<8).map { words[$0 * 3] + "*" }),
            ("a word and an unfinished one", starts.map { "\(words[6]) \($0)*" }),
            ("five words, one wrong", (0..<6).map { "\(words[20 + $0]) \(words[90 + $0]) zzqx \(words[300 + $0])" }),
        ]
        let last = try database.moments.recentMoments(
            from: .distantPast,
            to: .distantFuture,
            limit: 5
        ).map(\.timestamp).max()!.addingTimeInterval(120)
        let rules = Rules(last: last)
        for (place, source) in [("own", database), ("hidden", database.hiding(rules.filter))] {
            let panel = Perf.panel(source, folder)
            let queries = RecallQueries(
                database: source,
                searcher: ServiceSearch(database: source, engine: PerfEngine()),
                control: RecordingControl(dataDirectory: folder),
                dataDirectory: folder
            )
            for (name, list) in kinds {
                for mode in [SearchMode.hybrid, .keyword, .meaning] {
                    var rows: [String] = []
                    var secret = 0
                    for query in list {
                        for limit in ["10", "20"] {
                            let reply = try await queries.search(
                                QueryParameters(
                                    ["q": query, "limit": limit, "mode": mode.rawValue],
                                    now: last
                                )
                            )
                            for item in reply.results where item.kind == .screen {
                                secret += rules.hides(app: item.app, url: item.url, at: item.startedAt) ? 1 : 0
                            }
                            rows += reply.results.map {
                                "\($0.kind) \($0.startedAt.timeIntervalSince1970) \($0.snippet)"
                            }
                        }
                    }
                    Self.report("\(place), AI app, \(mode), \(name)", rows, secret)
                    rows = []
                    secret = 0
                    for query in list {
                        var request = SearchRequest(query: query, mode: mode, limit: 40)
                        request.askedAt = last
                        for item in try await panel.page(request).items {
                            if case .screen(let moment) = item.source,
                                rules.hides(app: moment.appName, url: moment.url, at: moment.timestamp)
                            {
                                secret += 1
                            }
                            rows.append("\(item.rowKey) \(item.similar) \(item.snippet)")
                        }
                    }
                    Self.report("\(place), Quick Search, \(mode), \(name)", rows, secret)
                }
                try compareWays(source, place, name, list, rules)
            }
        }
    }

    private func compareWays(
        _ source: RecallDatabase,
        _ place: String,
        _ name: String,
        _ list: [String],
        _ rules: Rules
    ) throws {
        var rows: [String] = []
        var different = 0
        var secret = 0
        for query in list {
            for (best, newest) in [(60, 10), (80, 20), (120, 40)] {
                let pages = try [true, false].map {
                    try source.moments.bestAndNewest(query, best: best, newest: newest, inOnePass: $0)
                }
                let lines = try [true, false].map {
                    try source.transcripts.bestAndNewest(query, best: best, newest: newest, inOnePass: $0)
                }
                different += pages[0].best == pages[1].best && pages[0].newest == pages[1].newest ? 0 : 1
                different += lines[0].best == lines[1].best && lines[0].newest == lines[1].newest ? 0 : 1
                for hit in pages[0].best + pages[0].newest + pages[1].best + pages[1].newest {
                    let moment = hit.moment
                    secret += rules.hides(app: moment.appName, url: moment.url, at: moment.timestamp) ? 1 : 0
                    rows.append("\(moment.id) \(hit.snippet)")
                }
            }
        }
        Self.report("\(place), both queries, \(name), \(different) differ", rows, secret)
    }

    private static func report(_ name: String, _ rows: [String], _ secret: Int) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in rows.joined(separator: "\n").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        print("OP\t\(name)\t0\t0\t0\t0\t\(rows.count) rows \(secret) from hidden places \(String(hash, radix: 16))")
    }
}

import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

struct SearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Find what was on screen or said, by words or by meaning."
    )

    @OptionGroup var data: DataOptions

    @Argument(help: "What to look for. In keyword mode every word must match; end a word with *.")
    var words: [String]

    @Option(help: "hybrid (default when a model is ready), keyword or meaning.")
    var mode: SearchMode?

    @Option(help: "screen, audio or all.")
    var kind: SearchKind = .all

    @Option(help: "Only this app, by name (Safari) or bundle ID. Screen text only.")
    var app: String?

    @Option(help: "Match a saved audio label such as \"Speaker 1\". Me finds existing Me labels.")
    var speaker: String?

    @Option(help: "Only after: 30m, 2h, 3d, today, yesterday, 2026-11-28 or \"2026-11-28 14:05\".")
    var since: String?

    @Option(help: "Only before this time, in the same forms as --since.")
    var until: String?

    @Option(help: "Show at most this many results.")
    var limit = 20

    @Flag(help: "Print JSON instead of text.")
    var json = false

    func validate() throws {
        guard limit > 0 else { throw ValidationError("--limit must be at least 1.") }
        _ = try Self.date(since, flag: "--since")
        _ = try Self.date(until, flag: "--until")
    }

    func run() async throws {
        let request = SearchRequest(
            query: words.joined(separator: " "),
            mode: mode ?? .hybrid,
            kind: kind,
            app: app,
            speaker: speaker,
            since: try Self.date(since, flag: "--since"),
            until: try Self.date(until, flag: "--until"),
            limit: limit
        )
        guard let database = try RecallDatabase.openForClaude(in: data.directory) else {
            print(json ? "[]" : MissingDatabase.line(in: data.directory))
            return
        }
        let setup = try MeaningSetup.load(dataDirectory: data.directory)
        let response = try await database.searchForClaude(
            request,
            in: data.directory,
            engine: setup.installedEngine(),
            unavailableReason: setup.unavailableReason
        )
        if json {
            if let note = response.note {
                FileHandle.standardError.write(Data((note + "\n").utf8))
            }
            print(try SearchItemFormatter.json(response))
        } else {
            print(SearchItemFormatter.text(response))
        }
    }

    private static func date(_ text: String?, flag: String) throws -> Date? {
        guard let text else { return nil }
        guard let date = SinceParser.date(from: text) else {
            throw ValidationError(
                "Cannot read \(flag) \(text). Try 2h, today, \"yesterday 10:00\" or 2026-11-28."
            )
        }
        return date
    }
}

extension SearchMode: ExpressibleByArgument {}
extension SearchKind: ExpressibleByArgument {}

import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

/// `recall search "flight to new york" --kind screen --since 2d`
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

    @Option(help: "Only this speaker label, such as me. Audio only.")
    var speaker: String?

    @Option(help: "Only after this time: 30m, 2h, 3d, today, yesterday or 2026-11-28.")
    var since: String?

    @Option(help: "Only before this time, in the same forms as --since.")
    var until: String?

    @Option(help: "Show at most this many results.")
    var limit = 20

    @Flag(help: "Print JSON instead of text.")
    var json = false

    func validate() throws {
        guard limit > 0 else { throw ValidationError("--limit must be at least 1.") }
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
        // On a Mac that never recorded, say so instead of creating a folder,
        // a database and a Keychain key just to search an empty file.
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print(json ? "[]" : "No recordings yet.")
            return
        }
        // Never downloads: a search uses the model only if it is already here.
        let setup = try MeaningSetup.load(dataDirectory: data.directory)
        let service = SearchService(
            database: database,
            engine: setup.installedEngine(),
            unavailableReason: setup.unavailableReason
        )
        let response = try await service.search(request)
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
            throw ValidationError("Cannot read \(flag) \(text). Try 2h, today or 2026-11-28.")
        }
        return date
    }
}

extension SearchMode: ExpressibleByArgument {}
extension SearchKind: ExpressibleByArgument {}

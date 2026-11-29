import ArgumentParser
import RecallKit
import RecallStorage

/// `recall search budget --app Safari --since 2h`
struct SearchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Find moments by the words that were on screen."
    )

    @OptionGroup var data: DataOptions

    @Argument(help: "Words to look for. Every word must match. End a word with * for a prefix.")
    var words: [String]

    @Option(help: "Show at most this many results.")
    var limit = 20

    @Option(help: "Only this app, by name (Safari) or bundle ID (com.apple.Safari).")
    var app: String?

    @Option(help: "Only moments after this time: 30m, 2h, 3d, today, yesterday or 2026-11-28.")
    var since: String?

    @Flag(help: "Print JSON instead of text.")
    var json = false

    func run() throws {
        let sinceDate = try since.map { text in
            guard let date = SinceParser.date(from: text) else {
                throw ValidationError("Cannot read --since \(text). Try 2h, today or 2026-11-28.")
            }
            return date
        }
        // On a Mac that never recorded, say so instead of creating a folder,
        // a database and a Keychain key just to search an empty file.
        guard let store = try MomentStore.openExisting(in: data.directory) else {
            print(json ? "[]" : "No recordings yet.")
            return
        }
        let hits = try store.search(
            words.joined(separator: " "),
            limit: limit,
            app: app,
            since: sinceDate
        )
        print(json ? try SearchResultFormatter.json(hits) : SearchResultFormatter.text(hits))
    }
}

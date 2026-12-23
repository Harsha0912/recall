import ArgumentParser
import Foundation
import RecallKit
import RecallServer

struct ContextCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "context",
        abstract: "Print a short note of recent windows and web searches to paste into any chat."
    )

    static let maximumMinutes = 24 * 60

    @OptionGroup var data: DataOptions

    @Option(help: "How far back: minutes (20m) or hours (2h), at most a day.")
    var last = "30m"

    func validate() throws {
        _ = try minutes()
    }

    func run() throws {
        let minutes = try minutes()
        guard let queries = try ServerSetup.recordedQueries(dataDirectory: data.directory) else {
            print(MissingDatabase.line(in: data.directory))
            return
        }
        print(try OutgoingText.shown(queries.currentContext(minutes: minutes)))
    }

    private func minutes() throws -> Int {
        guard let minutes = RecentDuration.minutes(from: last) else {
            throw ValidationError("Cannot read --last \(last). Try 20m, 30m or 2h, up to 24h.")
        }
        guard minutes <= Self.maximumMinutes else {
            throw ValidationError(
                "--last \(last) is too long. This note covers at most a day, so try 24h. "
                    + "To look further back, use recall search with --since."
            )
        }
        return minutes
    }
}

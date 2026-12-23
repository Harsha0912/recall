import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

struct PinsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pins",
        abstract: "List the windows you pinned, newest first."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "Show at most this many pins.")
    var limit = 50

    func validate() throws {
        guard limit > 0 else { throw ValidationError("--limit must be at least 1.") }
    }

    func run() throws {
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            let missing = MissingDatabase(in: data.directory)
            print(missing == .nothingRecorded ? "No pins yet." : missing.line)
            return
        }
        print(PinFormatter.text(try database.pins.newest(limit: limit)))
    }
}

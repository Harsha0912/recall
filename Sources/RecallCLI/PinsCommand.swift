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

    func run() throws {
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No pins yet.")
            return
        }
        print(PinFormatter.text(try database.pins.newest(limit: limit)))
    }
}

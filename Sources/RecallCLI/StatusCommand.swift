import ArgumentParser
import Foundation
import RecallKit
import RecallScreen
import RecallStorage

/// `recall status` shows where the data lives, how much there is, the
/// recording switches, what the menu bar app is doing, and whether this
/// terminal has the Accessibility permission.
struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the data folder, what is saved and what Recall.app is doing."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        print("Data folder:   \(directory.path)")

        // openExisting never creates a folder, a file or a Keychain key.
        if let database = try RecallDatabase.openExisting(in: directory) {
            print("Moments saved: \(try database.moments.count())")
            print("Transcripts:   \(try database.transcripts.count()) segments")
        } else {
            print("Moments saved: none. No recordings yet.")
        }

        let control = RecordingControl(dataDirectory: directory)
        do {
            print("Switches:      \(ControlLine.text(for: try control.read()))")
        } catch {
            print("Switches:      \(error)")
        }

        for line in AppStatusLines.lines(in: directory) {
            print(line)
        }

        // macOS answers this for the process asking, which is the terminal
        // app here, not Recall.app. Hence the separate label.
        let trusted = AccessibilityReader.isTrusted
        print("This terminal: Accessibility \(trusted ? "yes" : "no")")
        if !trusted {
            print("Run `recall permissions` to see how to turn it on for `recall capture`.")
        }
    }
}

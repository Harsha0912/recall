import ArgumentParser
import Foundation
import RecallKit
import RecallScreen
import RecallStorage

struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the data folder, what is saved and what Recall.app is doing."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        print("Data folder:   \(directory.path)")

        var purgePending = false
        if let database = try RecallDatabase.openExisting(in: directory) {
            print("Moments saved: \(try database.moments.count())")
            print("Transcripts:   \(try database.transcripts.count()) segments")
            purgePending = database.hasPendingPurge
        } else {
            print("Moments saved: none. No recordings yet.")
        }
        for line in StorageNotes.lines(in: directory, purgePending: purgePending) {
            print(line)
        }

        let control = RecordingControl(dataDirectory: directory)
        do {
            print("Switches:      \(ControlLine.text(for: try control.read()))")
        } catch {
            print("Switches:      \(error)")
        }

        let configured = try? ConfigFile.load(dataDirectory: directory).exclusions
        if let configured {
            print(PrivateWindowsLine.text(configured: configured.recordsPrivateWindows))
        }
        for line in AppStatusLines.lines(
            in: directory,
            configuredPrivateWindows: configured?.recordsPrivateWindows
        ) {
            print(line)
        }

        let trusted = AccessibilityReader.isTrusted
        print("This terminal: Accessibility \(trusted ? "yes" : "no")")
        if !trusted {
            print("Run `recall permissions` to see how to turn it on for `recall capture`.")
        }
    }
}

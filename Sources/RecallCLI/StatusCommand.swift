import ArgumentParser
import Foundation
import RecallCore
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
            let fromPixels = try database.moments.count(source: .ocr)
            print("Moments saved: \(try database.moments.count()), \(fromPixels) read from pixels")
            print("Transcripts:   \(try database.transcripts.count()) segments")
            purgePending = database.hasPendingPurge
        } else {
            print("Moments saved: none. No recordings yet.")
        }
        for line in StorageNotes.lines(in: directory, purgePending: purgePending) {
            print(line)
        }

        do {
            let config = try ConfigFile.load(dataDirectory: directory)
            let ocr = OCRFallbackPolicy.resolve(config: config, hardware: .current())
            print("OCR fallback:  \(ocr.text)")
        } catch {
            print("OCR fallback:  \(error)")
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

        let trusted = AccessibilityReader.isTrusted
        print("This terminal: Accessibility \(trusted ? "yes" : "no")")
        if !trusted {
            print("Run `recall permissions` to see how to turn it on for `recall capture`.")
        }
    }
}

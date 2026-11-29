import ArgumentParser
import Foundation
import RecallKit
import RecallScreen
import RecallStorage

/// `recall status` shows where the data lives, how much there is, and
/// whether capture has the permission it needs.
struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the data folder, the moment count and the Accessibility permission."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        let databaseURL = directory.appendingPathComponent(MomentStore.fileName)
        print("Data folder:   \(directory.path)")

        // Only open the database when it already exists, so `status` never
        // creates files or a Keychain key as a side effect.
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            let store = try MomentStore.open(in: directory)
            print("Moments saved: \(try store.count())")
        } else {
            print("Moments saved: 0 (no database yet)")
        }

        let trusted = AccessibilityReader.isTrusted ? "yes" : "no"
        print("Accessibility: \(trusted)")
        if !AccessibilityReader.isTrusted {
            print("Run `recall permissions` to see how to turn it on.")
        }
    }
}

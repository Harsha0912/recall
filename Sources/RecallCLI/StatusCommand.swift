import ArgumentParser
import Foundation
import RecallKit
import RecallScreen
import RecallStorage

/// `recall status` shows where the data lives, how much there is, what the
/// menu bar app is doing, and whether this terminal has the permission.
struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the data folder, the moment count and what Recall.app is doing."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        print("Data folder:   \(directory.path)")

        // openExisting never creates a folder, a file or a Keychain key.
        if let store = try MomentStore.openExisting(in: directory) {
            print("Moments saved: \(try store.count())")
        } else {
            print("Moments saved: none. No recordings yet.")
        }

        print("Recall app:    \(appLine(in: directory))")

        // macOS answers this for the process asking, which is the terminal
        // app here, not Recall.app. Hence the separate label.
        let trusted = AccessibilityReader.isTrusted
        print("This terminal: Accessibility \(trusted ? "yes" : "no")")
        if !trusted {
            print("Run `recall permissions` to see how to turn it on for `recall capture`.")
        }
    }

    /// One line from the file the menu bar app writes.
    private func appLine(in directory: URL) -> String {
        let status: AppStatus?
        do {
            status = try AppStatusFile.read(in: directory)
        } catch {
            return "cannot read \(AppStatusFile.fileName): \(error)"
        }
        guard let status else {
            return "no status yet (the app has not run with this data folder)"
        }
        if status.isStale() {
            return "not running (last seen \(Self.ago(status.writtenAt)))"
        }
        var parts = [
            "\(status.state.rawValue)",
            "pid \(status.pid)",
            "version \(status.version)",
            "Accessibility \(status.accessibilityTrusted ? "yes" : "no")",
        ]
        // The app rewrites the file at most every 30 s while nothing changes,
        // so say when the file was written rather than imply a capture time.
        parts.append("reported \(Self.ago(status.writtenAt))")
        if let last = status.lastCaptureAt,
            status.writtenAt.timeIntervalSince(last) > AppStatus.heartbeat
        {
            parts.append("no capture since \(Self.ago(last))")
        }
        if let message = status.message {
            parts.append(message)
        }
        return parts.joined(separator: ", ")
    }

    private static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        return seconds < 120 ? "\(seconds) s ago" : "\(seconds / 60) min ago"
    }
}

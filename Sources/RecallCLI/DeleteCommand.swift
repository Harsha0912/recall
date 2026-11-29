import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

/// `recall delete --last 15m --yes` deletes everything Recall saved in the
/// last 15 minutes: screen text, transcripts, audio and video.
struct DeleteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete everything recorded in the last few minutes."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "How far back to delete: 5m, 15m, 60m, or any minutes (m) or hours (h).")
    var last: String

    @Flag(help: "Really delete. Without it, the command only says what it would do.")
    var yes = false

    func run() throws {
        guard let minutes = RecentDuration.minutes(from: last) else {
            throw ValidationError("Cannot read --last \(last). Try 5m, 15m or 60m.")
        }
        guard yes else {
            print("This deletes everything Recall saved in the last \(minutes) minutes.")
            print("It cannot be undone. Run again with --yes to delete.")
            throw ExitCode.failure
        }
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No recordings yet.")
            return
        }
        // First the running app drops what it holds in memory, then the
        // saved rows and files go, so nothing saved in between survives.
        switch try BufferDiscardRequest(dataDirectory: data.directory).send() {
        case .confirmed:
            print("Recall.app dropped the audio and video it held in memory.")
        case .appNotRunning:
            break
        case .noAnswer:
            FileHandle.standardError.write(
                Data(
                    ("Recall.app did not confirm that it dropped what it holds in memory. "
                        + "Run `recall pause` first to be sure.\n").utf8
                )
            )
        }
        let deleter = RecentDeleter(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: data.directory)
        )
        let report = try deleter.deleteLast(minutes: minutes)
        print(report.summary)
        for failure in report.fileErrors {
            FileHandle.standardError.write(Data("could not delete \(failure)\n".utf8))
        }
        if !report.fileErrors.isEmpty {
            throw ExitCode.failure
        }
    }
}

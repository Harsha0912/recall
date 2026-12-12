import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

struct DeleteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete everything recorded in the last few minutes."
    )

    @OptionGroup var data: DataOptions

    @Option(
        help: "How far back to delete: 5m, 15m, 60m, 1d, or any minutes (m), hours (h) or days (d)."
    )
    var last: String

    @Flag(help: "Really delete. Without it, the command only says what it would do.")
    var yes = false

    func validate() throws {
        _ = try minutes()
    }

    func run() throws {
        let minutes = try minutes()
        guard yes else {
            let span = RecentDuration.phrase(minutes: minutes)
            print("This deletes everything Recall saved in the last \(span).")
            print("It cannot be undone. Run again with --yes to delete.")
            throw ExitCode.failure
        }
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No recordings yet.")
            return
        }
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
            mediaFolder: MediaFolder(dataDirectory: data.directory),
            digestPlainFolder: plainDigestFolder()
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

    private func plainDigestFolder() -> URL? {
        do {
            return try ConfigFile.load(dataDirectory: data.directory).digest.plainTextFolderURL()
        } catch {
            FileHandle.standardError.write(
                Data(
                    ("config.json cannot be read, so a plain text digest copy, if you set one, "
                        + "is not deleted: \(error)\n").utf8
                )
            )
            return nil
        }
    }

    private func minutes() throws -> Int {
        guard let minutes = RecentDuration.minutes(from: last) else {
            throw ValidationError("Cannot read --last \(last). Try 5m, 15m, 60m or 1d.")
        }
        return minutes
    }
}

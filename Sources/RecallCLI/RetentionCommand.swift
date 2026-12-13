import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct RetentionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "retention",
        abstract: "Delete audio and video older than the retention settings.",
        subcommands: [RetentionRunCommand.self]
    )
}

struct RetentionRunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the retention job now."
    )

    @OptionGroup var data: DataOptions

    @Flag(help: "Only say what would be deleted.")
    var dryRun = false

    func run() throws {
        let config = try ConfigFile.load(dataDirectory: data.directory)
        if !dryRun, GoogleDriveSwitch.isOn(in: data.directory) {
            FileHandle.standardError.write(Data((GoogleDriveSwitch.cleanupNote + "\n").utf8))
            throw ExitCode.failure
        }
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No recordings yet.")
            return
        }
        let directory = data.directory
        let job = RetentionJob(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: data.directory),
            policy: RetentionPolicy.resolve(config: config, hardware: HardwareTier.current()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore.open(in: directory) }
        )
        let report = try job.run(dryRun: dryRun)
        print(report.summary)
        for failure in report.fileErrors {
            FileHandle.standardError.write(Data("could not delete \(failure)\n".utf8))
        }
        if !report.fileErrors.isEmpty {
            throw ExitCode.failure
        }
    }
}

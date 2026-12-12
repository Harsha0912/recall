import ArgumentParser
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage

struct DigestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "digest",
        abstract: "Write one day's digest with the local model and print where the file went."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "The day to write, like 2026-11-28. Defaults to yesterday.")
    var day: String?

    @Flag(help: "Write the digest again even if that day's file exists.")
    var force = false

    func validate() throws {
        if let day, DigestDay.interval(of: day) == nil {
            throw ValidationError(DigestFailure.notADay(day).description)
        }
    }

    func run() async throws {
        let directory = data.directory
        var setup = try DigestSetup.load(dataDirectory: directory)
        let callMode = (try? RecordingControl(dataDirectory: directory).read().callMode) ?? false
        switch setup.decide(callMode: callMode, batteryLow: false, busy: false) {
        case .off(let reason), .wait(let reason):
            print("Digest: \(reason)")
            throw ExitCode.failure
        case .download:
            print(
                "Downloading \(setup.model.repository) (\(setup.model.gigabytes)) from "
                    + "huggingface.co…"
            )
            let progress = DownloadProgressPrinter().report
            let name = setup.model.file.path
            setup.folder = ModelFolder(
                root: setup.folder.root,
                fetch: ProgressFetch.fetch { progress(name, $0) }
            )
            try await setup.model.download(into: setup.folder)
        case .run:
            break
        }
        guard let generator = setup.generator() else {
            throw ValidationError(DigestFailure.modelMissing.description)
        }
        guard let database = try RecallDatabase.openExisting(in: directory) else {
            print("No recordings yet.")
            return
        }
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let wanted = day ?? DigestDay.name(of: yesterday)
        let writer = DigestWriter(
            database: database,
            folder: DigestFolder(dataDirectory: directory),
            generator: generator
        )
        let started = Date()
        let outcome: DigestWriter.Outcome
        do {
            outcome = try await writer.write(day: wanted, force: force)
            await generator.stop()
        } catch {
            await generator.stop()
            try? DigestStateFile.update(in: directory) {
                $0.failed(day: wanted, message: String(describing: error), at: Date())
            }
            throw error
        }
        switch outcome {
        case .written(let file):
            try? DigestStateFile.update(in: directory) { $0.written(day: wanted, at: Date()) }
            print("Wrote \(file.path) in \(Int(Date().timeIntervalSince(started))) s.")
        case .alreadyWritten(let file):
            print("\(file.path) already exists. Add --force to write it again.")
        case .nothingRecorded:
            print("Nothing was recorded on \(wanted), so no digest was written.")
        }
    }
}

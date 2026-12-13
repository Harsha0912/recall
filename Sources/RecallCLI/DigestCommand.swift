import ArgumentParser
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKeychain
import RecallKit
import RecallStorage

struct DigestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "digest",
        abstract: "Write one day's digest with the local model, or print one with --show."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "The day, like 2026-11-28. Defaults to yesterday.")
    var day: String?

    @Flag(help: "Print the day's digest instead of writing it.")
    var show = false

    @Flag(
        help: "Write the digest again even if the file exists, or for a day that is not over."
    )
    var force = false

    func validate() throws {
        if let day, DigestDay.interval(of: day) == nil {
            throw ValidationError(DigestFailure.notADay(day).description)
        }
    }

    var wantedDay: String {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        return day ?? DigestDay.name(of: yesterday)
    }

    static func refusal(day: String, force: Bool, now: Date, calendar: Calendar = .current)
        -> DigestFailure?
    {
        guard !force, let interval = DigestDay.interval(of: day, in: calendar),
            interval.end > now
        else { return nil }
        return .dayNotOver(day)
    }

    func run() async throws {
        let directory = data.directory
        let setup = try DigestSetup.load(dataDirectory: directory)
        let files = LazyMediaFiles(dataDirectory: directory, keyStore: KeychainKeyStore())
        let folder = setup.digestFolder(dataDirectory: directory, files: files)
        if show {
            guard let markdown = try folder.read(day: wantedDay) else {
                print("No digest for \(wantedDay).")
                throw ExitCode.failure
            }
            print(markdown)
            return
        }
        if let refusal = Self.refusal(day: wantedDay, force: force, now: Date()) {
            throw ValidationError(refusal.description)
        }
        let callMode = try RecordingControl(dataDirectory: directory).read().callMode
        switch setup.decide(callMode: callMode, batteryLow: false, busy: false) {
        case .off(let reason), .wait(let reason):
            print("Digest: \(reason)")
            throw ExitCode.failure
        case .download:
            try await download(setup)
        case .run:
            break
        }
        try folder.checkConsent()
        guard let generator = setup.generator() else {
            throw ValidationError(DigestFailure.modelMissing.description)
        }
        guard let watch = DatabaseFileWatch(dataDirectory: directory),
            let database = try RecallDatabase.openExisting(in: directory)
        else {
            print("No recordings yet.")
            return
        }
        guard let held = try ProcessLock.digestWorker.tryAcquire(in: directory) else {
            throw ValidationError(DigestFailure.busy.description)
        }
        defer { held.release() }
        let writer = DigestWriter(database: database, folder: folder, generator: generator)
        let started = Date()
        let outcome: DigestWriter.Outcome
        do {
            outcome = try await writer.writeFromCommand(
                day: wantedDay,
                force: force,
                databaseWatch: watch
            )
            await generator.stop()
        } catch {
            await generator.stop()
            _ = try? DigestStateFile.update(in: directory) {
                $0.failed(day: wantedDay, message: String(describing: error), at: Date())
            }
            throw error
        }
        switch outcome {
        case .written(let file):
            print("Wrote \(file.path) in \(Int(Date().timeIntervalSince(started))) s.")
            if let plain = folder.plainURL(day: wantedDay) {
                print("Plain text copy: \(plain.path)")
            }
        case .alreadyWritten(let file):
            print("\(file.path) already exists. Add --force to write it again.")
        case .nothingRecorded:
            print("Nothing was recorded on \(wantedDay), so no digest was written.")
        }
    }

    private func download(_ setup: DigestSetup) async throws {
        try setup.checkSpace()
        print(
            "Downloading \(setup.model.repository) (\(setup.model.gigabytes)) from huggingface.co…"
        )
        let progress = DownloadProgressPrinter().report
        let name = setup.model.file.path
        let folder = ModelFolder(
            root: setup.folder.root,
            fetch: ProgressFetch.fetch { progress(name, $0) }
        )
        try await setup.model.download(into: folder)
        _ = try? DigestStateFile.update(in: data.directory) {
            $0.downloadSucceeded()
        }
    }
}

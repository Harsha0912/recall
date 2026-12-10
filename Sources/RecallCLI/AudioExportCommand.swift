import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

/// `recall audio export 3 --out clip.m4a` decrypts one saved clip so you
/// can listen to it. The copy is NOT encrypted, so delete it afterwards.
struct AudioExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Decrypt one saved audio clip into a plain .m4a file."
    )

    @OptionGroup var data: DataOptions
    @OptionGroup var keys: KeychainOptions

    @Argument(help: "The clip's id, as recall audio record prints it.")
    var segmentID: Int64

    @Option(help: ArgumentHelp("Where to write the .m4a file.", valueName: "file"))
    var out: String

    func run() throws {
        let outURL = URL(fileURLWithPath: out)
        guard !FileManager.default.fileExists(atPath: outURL.path) else {
            throw ValidationError("\(out) already exists. Pick a new file name.")
        }
        let directory = data.directory
        let keyStore = keys.keyStore
        guard let database = try RecallDatabase.openExisting(in: directory, keyStore: keyStore)
        else {
            print("No recordings yet.")
            throw ExitCode.failure
        }
        guard let segment = try database.audioSegments.segment(id: segmentID) else {
            throw ValidationError("There is no audio clip with id \(segmentID).")
        }
        let store = try EncryptedFileStore.open(in: directory, keyStore: keyStore)
        guard
            FileManager.default.createFile(
                atPath: outURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw ValidationError("Cannot create \(out).")
        }
        let output = try FileHandle(forWritingTo: outURL)
        do {
            defer { try? output.close() }
            try store.forEachChunk(of: segment.file) { try output.write(contentsOf: $0) }
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
        print("Wrote \(AudioRecordCommand.line(for: segment)) to \(out).")
        print("That copy is not encrypted. Delete it when you are done listening.")
    }
}

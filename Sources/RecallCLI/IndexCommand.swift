import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

/// `recall index status` and `recall index run`: the meaning search index.
struct IndexCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index",
        abstract: "Show or build the meaning search index.",
        subcommands: [
            IndexStatusCommand.self, IndexRunCommand.self, IndexRetryFailedCommand.self,
            IndexWorkerCommand.self,
        ]
    )

    /// How many rows have vectors, how many wait, and which model.
    struct IndexStatusCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Show how much of your history meaning search covers."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            let setup = try MeaningSetup.load(dataDirectory: data.directory)
            print("Model:       \(setup.model.repository) (\(setup.tier.rawValue) tier)")
            let downloaded = setup.folder.isDownloaded(setup.model)
            print("Downloaded:  \(downloaded ? "yes" : "no"), in \(setup.folder.root.path)")
            if !downloaded {
                print("             \(setup.unavailableReason)")
            }
            guard let database = try RecallDatabase.openExisting(in: data.directory) else {
                print("Index:       no recordings yet.")
                return
            }
            let counts = try database.embeddings.counts(model: setup.model.id)
            for line in IndexStatusLines.lines(for: counts) {
                print(line)
            }
        }
    }

    /// Embeds every waiting row now, downloading the model first if needed.
    struct IndexRunCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Index everything that is waiting, now. Downloads the model the first time."
        )

        @OptionGroup var data: DataOptions

        func run() async throws {
            let setup = try MeaningSetup.load(dataDirectory: data.directory)
            guard let database = try RecallDatabase.openExisting(in: data.directory) else {
                print("No recordings yet.")
                return
            }
            if !setup.folder.isDownloaded(setup.model) {
                let megabytes = setup.model.downloadBytes / 1_000_000
                print(
                    "Downloading \(setup.model.repository) (\(megabytes) MB) from huggingface.co…"
                )
            }
            let indexer = EmbeddingIndexer(
                database: database,
                engine: setup.engine(),
                unavailableReason: setup.unavailableReason,
                battery: .never
            )
            let started = Date()
            let embedded = try await indexer.indexAll()
            let seconds = Date().timeIntervalSince(started)
            print("Indexed \(embedded) rows in \(String(format: "%.1f", seconds)) s.")
            let counts = try database.embeddings.counts(model: setup.model.id)
            if counts.failedTotal > 0 {
                print(IndexStatusLines.failedNote(counts.failedTotal))
            }
            if counts.pendingTotal > 0 {
                print(
                    "\(counts.pendingTotal) rows still wait: they changed in the last "
                        + "\(Int(EmbeddingIndexer.settleDelay)) seconds."
                )
            }
        }
    }
}

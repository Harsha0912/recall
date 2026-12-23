import ArgumentParser
import RecallKit
import RecallStorage

struct IndexRetryFailedCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "retry-failed",
        abstract: "Queue the rows that could not be embedded so the index tries them again."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let setup = try MeaningSetup.load(dataDirectory: data.directory)
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print(MissingDatabase.line(in: data.directory))
            return
        }
        let cleared = try database.embeddings.clearFailures(model: setup.model.id)
        print("Queued \(cleared) rows again. Recall.app or `recall index run` embeds them.")
    }
}

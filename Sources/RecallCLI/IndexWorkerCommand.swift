import ArgumentParser
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit

extension HardwareTier: ExpressibleByArgument {}

struct IndexWorkerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "worker",
        abstract: "Turn text into vectors over standard input and output, for Recall.app.",
        shouldDisplay: false
    )

    @Option var tier: HardwareTier

    func run() async throws {
        guard let engine = MeaningSetup(tier: tier, worker: nil).inProcessEngine() else {
            throw ValidationError(
                EmbeddingEngines.unavailableReason(for: tier, folder: .standard())
            )
        }
        let parentWatch = ParentWatch(parent: getppid()) { Foundation.exit(0) }
        try await EmbeddingWorker(engine: engine).serve(FileHandle.standardInput.bytes.lines) {
            print($0)
            fflush(stdout)
        }
        withExtendedLifetime(parentWatch) {}
    }
}

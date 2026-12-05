import ArgumentParser
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallLlama

struct DigestWorkerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "worker",
        abstract: "Write digest text with the local model over standard input and output.",
        shouldDisplay: false
    )

    @Option var tier: HardwareTier

    func run() async throws {
        let parentWatch = ParentWatch(parent: getppid()) { Foundation.exit(0) }
        let generator = LlamaDigestGenerator(model: .forTier(tier), folder: .standard())
        try await DigestWorker(generator: generator).serve(FileHandle.standardInput.bytes.lines) {
            print($0)
            fflush(stdout)
        }
        withExtendedLifetime(parentWatch) {}
    }
}

actor LlamaDigestGenerator: DigestTextGenerator {
    private let model: DigestModel
    private let folder: ModelFolder
    private var loaded: LlamaGenerator?

    init(model: DigestModel, folder: ModelFolder) {
        self.model = model
        self.folder = folder
    }

    func prepare() async throws -> String {
        _ = try await generator()
        return model.id
    }

    func generate(system: String, user: String, maxTokens: Int) async throws -> DigestGeneration {
        let output = try await generator().generate(
            system: system,
            user: user,
            maxTokens: maxTokens
        )
        return DigestGeneration(
            text: output.text,
            promptTokens: output.promptTokens,
            generatedTokens: output.generatedTokens,
            promptSeconds: output.promptSeconds,
            generateSeconds: output.generateSeconds,
            trimmedCharacters: output.trimmedCharacters
        )
    }

    private func generator() async throws -> LlamaGenerator {
        if let loaded {
            return loaded
        }
        let file = try await model.download(into: folder)
        let fresh = try LlamaGenerator(modelFile: file, contextTokens: model.contextTokens)
        loaded = fresh
        return fresh
    }
}

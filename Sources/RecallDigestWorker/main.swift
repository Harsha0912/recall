import Foundation
import RecallCore
import RecallDigest
import RecallLlama

final class LlamaTextModel: DigestTextModel {
    private let generator: LlamaGenerator

    init(modelFile: URL, contextTokens: Int) throws {
        generator = try LlamaGenerator(modelFile: modelFile, contextTokens: contextTokens)
    }

    func generate(_ prompt: DigestPrompt) throws -> DigestGeneration {
        let output = try generator.generate(
            system: prompt.system,
            user: prompt.user,
            maxTokens: prompt.maxTokens,
            grammar: prompt.grammar
        )
        return DigestGeneration(
            text: output.text,
            promptTokens: output.promptTokens,
            generatedTokens: output.generatedTokens,
            promptSeconds: output.promptSeconds,
            generateSeconds: output.generateSeconds,
            stoppedAtLimit: output.stoppedAtLimit,
            trimmedCharacters: output.trimmedCharacters
        )
    }
}

func option(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    return arguments[index + 1]
}

guard let modelPath = option("--model") else {
    FileHandle.standardError.write(Data("usage: recall-digest-worker --model FILE.gguf\n".utf8))
    exit(2)
}
let contextTokens = option("--context").flatMap(Int.init) ?? 8_192
let parentWatch = ParentWatch(parent: getppid()) { exit(0) }
let lines = AnyIterator { readLine(strippingNewline: true) }
DigestWorkerLoop {
    try LlamaTextModel(modelFile: URL(fileURLWithPath: modelPath), contextTokens: contextTokens)
}
.serve(IteratorSequence(lines)) { reply in
    print(reply)
    fflush(stdout)
}
withExtendedLifetime(parentWatch) {}

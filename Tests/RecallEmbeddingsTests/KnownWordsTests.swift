import Foundation
import RecallTestSupport
import Testing

@testable import RecallEmbeddings

private struct WordEngine: EmbeddingEngine {
    let modelID = "words"
    let dimensions = 1
    let maxCharacters = 10

    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] { [] }
    func knownWords(_ words: [String]) async throws -> Set<String>? {
        Set(words).intersection(["meeting", "road"])
    }
}

private func reply(from engine: any EmbeddingEngine, words: [String]) async throws
    -> EmbeddingWorkerReply
{
    let line = try EmbeddingWorkerLine.encode(EmbeddingWorkerRequest.known(words))
    return try EmbeddingWorkerLine.decode(
        EmbeddingWorkerReply.self,
        from: await EmbeddingWorker(engine: engine).reply(to: line)
    )
}

@Test func theWorkerSaysWhichWordsItsModelKnows() async throws {
    let answer = try await reply(from: WordEngine(), words: ["road", "raod", "meeting"])

    #expect(answer == .known(["meeting", "road"]))
}

@Test func aModelWithoutAWordListCallsNothingMisspelled() async throws {
    let answer = try await reply(from: HashingEmbeddingEngine(), words: ["raod"])

    #expect(answer == .known(["raod"]))
}

@Test func aWorkerThatCannotAnswerAboutWordsKeepsRunning() async throws {
    let script = try FakeWorkerScript()
    let engine = script.engine()

    #expect(try await engine.knownWords(["raod"]) == nil)
    #expect(try await engine.embed(["road"], as: .query) == [[0.6, 0.8]])
    #expect(script.launches() == 1)
    await engine.stop()
}

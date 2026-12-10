import Testing

@testable import RecallEmbeddings

private func reply(to request: EmbeddingWorkerRequest) async throws -> EmbeddingWorkerReply {
    let worker = EmbeddingWorker(engine: HashingEmbeddingEngine(dimensions: 8))
    let line = try EmbeddingWorkerLine.encode(request)
    return try EmbeddingWorkerLine.decode(
        EmbeddingWorkerReply.self,
        from: await worker.reply(to: line)
    )
}

@Test func theWorkerSaysReadyOnceTheModelIsLoaded() async throws {
    #expect(try await reply(to: .prepare) == .isReady)
}

@Test func theWorkerAnswersATextWithItsVector() async throws {
    let expected = try await HashingEmbeddingEngine(dimensions: 8).embed(["budget"], as: .document)

    #expect(try await reply(to: .embed("budget", as: .document)) == .vector(expected[0]))
}

@Test func theWorkerAnswersGarbageWithAnErrorAndKeepsGoing() async throws {
    let worker = EmbeddingWorker(engine: HashingEmbeddingEngine(dimensions: 8))
    var written: [String] = []
    let lines = AsyncStream<String> { continuation in
        continuation.yield("not json")
        continuation.yield(#"{"text":"budget","purpose":"query"}"#)
        continuation.finish()
    }

    try await worker.serve(lines) { written.append($0) }

    #expect(written.count == 2)
    #expect(written[0].contains("error"))
    #expect(written[1].contains("vector"))
}

@Test func requestsAndRepliesAreSingleLines() throws {
    let line = try EmbeddingWorkerLine.encode(EmbeddingWorkerRequest.embed("a\nb", as: .document))

    #expect(!line.contains("\n"))
}

@Test func unicodeLineBreaksStayInsideOneLine() throws {
    let text = "a\u{85}b\u{2028}c\u{2029}d"
    let line = try EmbeddingWorkerLine.encode(EmbeddingWorkerRequest.embed(text, as: .document))

    let decoded = try EmbeddingWorkerLine.decode(EmbeddingWorkerRequest.self, from: line)
    let breaksLine = line.contains(where: \.isNewline)
    #expect(!breaksLine)
    #expect(decoded.text == text)
}

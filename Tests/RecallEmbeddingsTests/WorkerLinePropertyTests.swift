import Testing

@testable import RecallEmbeddings

private let pieces = [
    "a", " ", "é", "🎉", "\"", "\\", "/", "\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}",
    "\u{301}", "\u{308}", "\u{20DD}", "\u{0}", "\u{1B}",
]

private let lineBreaks: Set<Unicode.Scalar> = ["\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"]

private func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
    items[Int.random(in: 0..<items.count, using: &rng)]
}

@Test(arguments: 1...200) func workerLineIsOneLineAndRoundTrips(seed: UInt64) throws {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let text = (0..<Int.random(in: 0...20, using: &rng)).map { _ in pick(pieces, &rng) }.joined()
    let request = EmbeddingWorkerRequest.embed(text, as: pick([.query, .document], &rng))
    let reply = EmbeddingWorkerReply.failed(text)
    let requestLine = try EmbeddingWorkerLine.encode(request)
    let replyLine = try EmbeddingWorkerLine.encode(reply)
    for line in [requestLine, replyLine] {
        #expect(
            !line.unicodeScalars.contains(where: lineBreaks.contains),
            "\(text.debugDescription)"
        )
    }
    let decodedRequest = try EmbeddingWorkerLine.decode(
        EmbeddingWorkerRequest.self,
        from: requestLine
    )
    let decodedReply = try EmbeddingWorkerLine.decode(EmbeddingWorkerReply.self, from: replyLine)
    #expect(
        decodedRequest.text.map { Array($0.unicodeScalars) } == Array(text.unicodeScalars),
        "\(text.debugDescription)"
    )
    #expect(decodedRequest.purpose == request.purpose, "\(text.debugDescription)")
    #expect(
        decodedReply.error.map { Array($0.unicodeScalars) } == Array(text.unicodeScalars),
        "\(text.debugDescription)"
    )
}

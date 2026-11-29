import Testing

@testable import RecallEmbeddings

@Test func shortTextIsOneChunk() {
    let chunker = TextChunker(maxCharacters: 100, overlap: 20)
    #expect(chunker.chunks(of: "  hello world  ") == ["hello world"])
    #expect(chunker.chunks(of: "").isEmpty)
    #expect(chunker.chunks(of: "\n\n").isEmpty)
}

@Test func longTextIsCutAtSpacesWithOverlap() {
    let words = (1...60).map { "word\($0)" }.joined(separator: " ")
    let chunker = TextChunker(maxCharacters: 100, overlap: 30)

    let chunks = chunker.chunks(of: words)

    #expect(chunks.count > 1)
    #expect(chunks.allSatisfy { $0.count <= 100 })
    // No word is cut in half.
    let allWords = Set(words.split(separator: " ").map(String.init))
    for chunk in chunks {
        #expect(chunk.split(separator: " ").allSatisfy { allWords.contains(String($0)) })
    }
    // Neighbours share text, and together they cover every word.
    let lastWordOfFirst = String(chunks[0].split(separator: " ").last ?? "")
    #expect(chunks[1].split(separator: " ").contains { $0 == lastWordOfFirst })
    #expect(Set(chunks.flatMap { $0.split(separator: " ").map(String.init) }) == allWords)
}

@Test func textWithoutSpacesStillEnds() {
    let chunker = TextChunker(maxCharacters: 10, overlap: 3)
    let chunks = chunker.chunks(of: String(repeating: "x", count: 25))
    #expect(chunks.map(\.count) == [10, 10, 10, 4])
}

@Test func chunksStopAtTheLimit() {
    let chunker = TextChunker(maxCharacters: 10, overlap: 2, maxChunks: 3)
    #expect(chunker.chunks(of: String(repeating: "abcd ", count: 100)).count == 3)
}

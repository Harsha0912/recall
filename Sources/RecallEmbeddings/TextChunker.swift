import Foundation

public struct TextChunker: Sendable {
    public var maxCharacters: Int
    public var overlap: Int
    public var maxChunks: Int

    public init(maxCharacters: Int, overlap: Int = 200, maxChunks: Int = 16) {
        precondition(overlap < maxCharacters, "overlap must be shorter than a chunk")
        self.maxCharacters = maxCharacters
        self.overlap = overlap
        self.maxChunks = maxChunks
    }

    public func chunks(of text: String) -> [String] {
        let characters = Array(text)
        var chunks: [String] = []
        var start = 0
        while start < characters.count, chunks.count < maxChunks {
            var end = min(start + maxCharacters, characters.count)
            if end < characters.count, let space = lastSpace(in: characters, from: start, to: end) {
                end = space
            }
            let chunk = String(characters[start..<end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty {
                chunks.append(chunk)
            }
            if end == characters.count {
                break
            }
            start = wordStart(in: characters, near: max(end - overlap, start + 1), before: end)
        }
        return chunks
    }

    private func wordStart(in characters: [Character], near position: Int, before limit: Int) -> Int
    {
        var index = position
        while index < limit, !characters[index - 1].isWhitespace {
            index += 1
        }
        return index < limit ? index : position
    }

    private func lastSpace(in characters: [Character], from start: Int, to end: Int) -> Int? {
        let earliest = start + (end - start) / 2
        return (earliest..<end).last { characters[$0].isWhitespace }
    }
}

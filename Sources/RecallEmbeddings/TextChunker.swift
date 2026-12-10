import Foundation

/// Cuts long text into overlapping pieces small enough for a model.
///
/// A model reads a limited number of tokens and blurs the meaning of a long
/// text into one vector, so a whole web page becomes several chunks, each
/// with its own vector. Neighbouring chunks share `overlap` characters, so a
/// sentence cut at a chunk border still appears whole in one of them.
public struct TextChunker: Sendable {
    public var maxCharacters: Int
    public var overlap: Int
    /// Text past this many chunks is not embedded. Keyword search still
    /// finds it. This keeps one 50,000-character page from costing as much
    /// as fifty ordinary moments.
    public var maxChunks: Int

    public init(maxCharacters: Int, overlap: Int = 200, maxChunks: Int = 16) {
        precondition(overlap < maxCharacters, "overlap must be shorter than a chunk")
        self.maxCharacters = maxCharacters
        self.overlap = overlap
        self.maxChunks = maxChunks
    }

    /// The chunks of `text`, in order. Empty text gives no chunks.
    ///
    /// A chunk ends at the last space before the limit when there is one, so
    /// words are not cut in half.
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

    /// The first word start at or after `position`, so the overlap does not
    /// begin halfway through a word. Text with no space until `limit` starts
    /// at `position` anyway.
    private func wordStart(in characters: [Character], near position: Int, before limit: Int) -> Int
    {
        var index = position
        while index < limit, !characters[index - 1].isWhitespace {
            index += 1
        }
        return index < limit ? index : position
    }

    /// The position of the last space in the second half of `start..<end`,
    /// so a chunk never shrinks to almost nothing just to end on a space.
    private func lastSpace(in characters: [Character], from start: Int, to end: Int) -> Int? {
        let earliest = start + (end - start) / 2
        return (earliest..<end).last { characters[$0].isWhitespace }
    }
}

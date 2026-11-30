import RecallCore
import RecallEmbeddings
import RecallStorage

enum EmbeddingText {
    static func chunks(of moment: Moment, maxCharacters: Int) -> [String] {
        let header = "\(moment.appName) | \(moment.windowTitle)"
        let room = max(maxCharacters - header.count - 1, maxCharacters / 2)
        let pieces = chunker(maxCharacters: room).chunks(of: moment.text)
        guard !pieces.isEmpty else { return [header] }
        return pieces.map { header + "\n" + $0 }
    }

    static func chunks(of record: TranscriptRecord, maxCharacters: Int) -> [String] {
        chunker(maxCharacters: maxCharacters).chunks(of: record.text)
    }

    private static func chunker(maxCharacters: Int) -> TextChunker {
        TextChunker(maxCharacters: maxCharacters, overlap: min(200, maxCharacters / 4))
    }
}

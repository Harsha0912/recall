import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

enum EmbeddingText {
    static func chunks(
        of moment: Moment,
        maxCharacters: Int,
        chrome: Set<String> = []
    ) -> [String] {
        let header = "\(moment.appName) | \(moment.windowTitle)"
        let room = max(maxCharacters - header.count - 1, maxCharacters / 2)
        let blocks = TextBlocks(
            minimum: max(1, room / 8),
            target: max(1, room * 3 / 5),
            maximum: max(1, room)
        )
        let text = chrome.isEmpty ? moment.text : ChromeLines.strip(moment.text, chrome: chrome)
        let pieces = blocks.split(text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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

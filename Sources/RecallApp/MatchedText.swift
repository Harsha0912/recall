import SwiftUI

struct MatchedText: View, Equatable {
    static let mark = "recall.search.match"

    let text: String
    let matches: SearchMatches
    let current: Int?

    private var target: Range<String.Index>? {
        guard let current, matches.stops.indices.contains(current) else { return nil }
        return matches.stops[current]
    }

    var body: some View {
        styled(through: text.endIndex)
            .textSelection(.enabled)
            .background(alignment: .topLeading) {
                if let target {
                    styled(through: target.upperBound)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .accessibilityHidden(true)
                        .overlay(alignment: .bottom) {
                            Color.clear.frame(height: 1).id(Self.mark)
                        }
                }
            }
    }

    private func styled(through end: String.Index) -> some View {
        Text(marked(through: end))
            .font(.body)
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    func marked(through end: String.Index) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for range in matches.words where range.upperBound <= end {
            result += AttributedString(text[start..<range.lowerBound])
            var word = AttributedString(text[range])
            word.font = .body.weight(.semibold)
            word.backgroundColor = Color.yellow.opacity(0.32)
            result += word
            start = range.upperBound
        }
        result += AttributedString(text[start..<max(start, end)])
        return result
    }
}

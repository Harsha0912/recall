import Foundation
import RecallCore

public enum Diversify {
    public static let nearDistance = 3

    public static func apply(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var screens: [Int: [Int]] = [:]
        for item in items {
            guard case .screen(let moment) = item.source,
                moment.text.contains(where: { $0.isLetter || $0.isNumber })
            else {
                kept.append(item)
                continue
            }
            let text = comparable(moment.text)
            let key = text.hashValue
            if let match = screens[key]?.first(where: { index in
                guard case .screen(let other) = kept[index].source, moment.url == other.url,
                    nearby(moment, other)
                else { return false }
                return moment.text == other.text || text == comparable(other.text)
            }) {
                kept[match].similar += 1
                kept[match].groupedScreenIDs.append(moment.id)
                continue
            }
            screens[key, default: []].append(kept.count)
            kept.append(item)
        }
        return kept
    }

    private static func comparable(_ text: String) -> String {
        autoreleasepool {
            let words = text.lowercased().replacingOccurrences(
                of: #"(?<=\p{L})\.(?=\p{L})|(?<=[\p{L}\p{N}])[,.:;](?=\s|$)"#,
                with: " ",
                options: .regularExpression
            )
            return words.replacingOccurrences(
                of: #"\s{2,}|[^\S ]"#,
                with: " ",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func nearby(_ left: Moment, _ right: Moment) -> Bool {
        let (first, last) = left.timestamp <= right.timestamp ? (left, right) : (right, left)
        let end = max(first.timestamp, first.updatedAt ?? first.timestamp)
        return last.timestamp.timeIntervalSince(end) <= SessionSplitter.maximumGap
    }
}

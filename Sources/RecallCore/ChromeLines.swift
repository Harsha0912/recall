import Foundation

public enum ChromeLines {
    static let window = 200
    static let minimumTexts = 5
    static let maxLength = 40
    static let share = 0.6

    public static func detect(_ texts: [String]) -> Set<String> {
        let recent = texts.suffix(window)
        guard recent.count >= minimumTexts else { return [] }
        let needed = share * Double(recent.count)
        var counts: [String: (count: Int, last: Int)] = [:]
        for (index, text) in recent.enumerated() {
            let canEnter = Double(recent.count - index) >= needed
            eachShortLine(in: text) { line in
                if let item = counts.index(forKey: line) {
                    if counts.values[item].last != index {
                        counts.values[item].last = index
                        counts.values[item].count += 1
                    }
                } else if canEnter {
                    counts[line] = (1, index)
                }
            }
        }
        return Set(counts.compactMap { Double($0.value.count) >= needed ? $0.key : nil })
    }

    public static func strip(_ text: String, chrome: Set<String>) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !chrome.contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n")
    }

    private static func eachShortLine(in text: String, emit: (String) -> Void) {
        var text = text
        text.withUTF8 { bytes in
            var start = 0
            var nonASCII = false
            var special = false
            for end in 0...bytes.count {
                if end < bytes.count && !(10...13).contains(bytes[end]) {
                    if bytes[end] > 127 {
                        nonASCII = true
                        if bytes[end] == 0x85 || bytes[end] == 0xA8 || bytes[end] == 0xA9 {
                            special = true
                        }
                    }
                    continue
                }
                if nonASCII {
                    let segment = String(decoding: bytes[start..<end], as: UTF8.self)
                    if special {
                        segment.split(whereSeparator: \.isNewline).forEach {
                            consume($0, emit: emit)
                        }
                        special = false
                    } else {
                        consume(segment[...], emit: emit)
                    }
                    nonASCII = false
                } else {
                    var stop = end
                    while start < stop && (bytes[start] == 32 || bytes[start] == 9) {
                        start += 1
                    }
                    while start < stop && (bytes[stop - 1] == 32 || bytes[stop - 1] == 9) {
                        stop -= 1
                    }
                    if start < stop && stop - start < maxLength {
                        emit(String(decoding: bytes[start..<stop], as: UTF8.self))
                    }
                }
                start = end + 1
            }
        }
    }

    private static func consume(_ line: Substring, emit: (String) -> Void) {
        let label: String
        if let first = line.unicodeScalars.first, let last = line.unicodeScalars.last,
            CharacterSet.whitespaces.contains(first) || CharacterSet.whitespaces.contains(last)
        {
            label = line.trimmingCharacters(in: .whitespaces)
        } else {
            label = String(line)
        }
        if !label.isEmpty
            && (label.utf8.count < maxLength || label.prefix(maxLength).count < maxLength)
        {
            emit(label)
        }
    }
}

import Foundation

public struct TextBlocks: Equatable, Sendable {
    public static let storage = TextBlocks(minimum: 64, target: 512, maximum: 2_048)

    public var minimum: Int
    public var target: Int
    public var maximum: Int
    public var cutEvery: UInt64 = 4

    public init(minimum: Int, target: Int, maximum: Int) {
        precondition(0 < minimum && minimum <= target && target <= maximum)
        self.minimum = minimum
        self.target = target
        self.maximum = maximum
    }

    public func split(_ text: String) -> [String] {
        var blocks: [String] = []
        var current = ""
        var currentBytes = 0
        for line in Self.lines(of: text) {
            let bytes = line.utf8.count
            if bytes > maximum {
                if !current.isEmpty {
                    blocks.append(current)
                    current = ""
                    currentBytes = 0
                }
                blocks += pieces(of: line)
                continue
            }
            if currentBytes + bytes > maximum {
                blocks.append(current)
                current = ""
                currentBytes = 0
            }
            current += line
            currentBytes += bytes
            if currentBytes >= target
                || (currentBytes >= minimum && Self.hash(line) % cutEvery == 0)
            {
                blocks.append(current)
                current = ""
                currentBytes = 0
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }
        return blocks
    }

    public static func hash(_ text: some StringProtocol) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    static func lines(of text: String) -> [Substring] {
        var lines: [Substring] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if text[index].isNewline {
                lines.append(text[start..<next])
                start = next
            }
            index = next
        }
        if start < text.endIndex {
            lines.append(text[start...])
        }
        return lines
    }

    private func pieces(of line: Substring) -> [String] {
        var pieces: [String] = []
        var rest = line
        while rest.utf8.count > maximum {
            var end = rest.startIndex
            var bytes = 0
            var lastSpace: Substring.Index?
            while end < rest.endIndex {
                let size = rest[end].utf8.count
                guard bytes + size <= maximum else { break }
                bytes += size
                end = rest.index(after: end)
                if rest[rest.index(before: end)].isWhitespace, bytes >= maximum / 2 {
                    lastSpace = end
                }
            }
            let cut = lastSpace ?? (end > rest.startIndex ? end : rest.index(after: end))
            pieces.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        if !rest.isEmpty {
            pieces.append(String(rest))
        }
        return pieces
    }
}

import Foundation

enum TextBytes {
    enum Kind {
        case word, symbol, space, newline
    }

    static func ready(_ text: String, folding: (String) -> String) -> String {
        text.utf8.allSatisfy { $0 < 128 } ? text : folding(text)
    }

    static func hasNothingToFold(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            var index = 0
            while index < bytes.count {
                switch bytes[index] {
                case 0..<0x80:
                    index += 1
                case 0xC2 where bytes[index + 1] >= 0xA0:
                    index += 2
                case 0xE2 where bytes[index + 1] == 0x80 && bytes[index + 2] >= 0x90:
                    index += 3
                default:
                    return false
                }
            }
            return true
        }
    }

    @inline(__always)
    static func kind(of bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> (Kind, width: Int) {
        let byte = bytes[index]
        return byte < 128 ? (ascii(byte), 1) : wide(bytes, at: index)
    }

    private static func wide(
        _ bytes: UnsafeBufferPointer<UInt8>,
        at index: Int
    ) -> (Kind, width: Int) {
        let byte = bytes[index]
        let width = min(byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2, bytes.count - index)
        var value = UInt32(byte) & (0xFF >> UInt32(width + 1))
        for next in 1..<max(width, 1) { value = value << 6 | UInt32(bytes[index + next] & 0x3F) }
        guard let scalar = Unicode.Scalar(value) else { return (.symbol, width) }
        if value == 0x85 || value == 0x2028 || value == 0x2029 { return (.newline, width) }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil
            || properties.generalCategory == .nonspacingMark
        {
            return (.word, width)
        }
        return (properties.isWhitespace ? .space : .symbol, width)
    }

    static func lowercase(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte | 32 : byte
    }

    static func matches(
        _ word: [UInt8],
        in bytes: UnsafeBufferPointer<UInt8>,
        at start: Int
    ) -> Bool {
        guard start + word.count <= bytes.count else { return false }
        for offset in word.indices where lowercase(bytes[start + offset]) != word[offset] {
            return false
        }
        return true
    }

    static func initials(of words: [[UInt8]]) -> [Bool] {
        var initials = [Bool](repeating: false, count: 256)
        for word in words where !word.isEmpty { initials[Int(word[0])] = true }
        return initials
    }

    static func lines(in text: String, containing words: [String]) -> Set<String> {
        let words = words.map { Array($0.utf8) }
        let initials = initials(of: words)
        var text = ready(text) { $0.lowercased() }
        return text.withUTF8 { bytes in
            var found: Set<String> = []
            var start = 0
            var hit = false
            var index = 0
            while index <= bytes.count {
                let (kind, width) = index < bytes.count ? kind(of: bytes, at: index) : (.newline, 1)
                if kind == .newline {
                    if hit {
                        let line = String(decoding: bytes[start..<index], as: UTF8.self)
                        found.insert(line.lowercased().trimmingCharacters(in: .whitespaces))
                    }
                    start = index + width
                    hit = false
                } else if !hit, initials[Int(lowercase(bytes[index]))] {
                    hit = words.contains { matches($0, in: bytes, at: index) }
                }
                index += width
            }
            return found
        }
    }

    static func hasWord(_ word: String, in text: String) -> Bool {
        let word = Array(word.utf8)
        if hasWord(word, exactly: text) { return true }
        var text = text
        let accented = text.withUTF8 { bytes in
            var found: [String] = []
            var start = 0
            var isPlain = true
            for index in 0...bytes.count {
                if index < bytes.count, bytes[index] >= 128 || ascii(bytes[index]) == .word {
                    isPlain = isPlain && bytes[index] < 128
                    continue
                }
                if !isPlain, index - start >= word.count {
                    found.append(String(decoding: bytes[start..<index], as: UTF8.self))
                }
                start = index + 1
                isPlain = true
            }
            return found
        }
        return accented.contains { piece in
            hasWord(
                word,
                exactly: piece.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: nil
                )
            )
        }
    }

    private static func hasWord(_ word: [UInt8], exactly text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard let first = word.first, bytes.count >= word.count else { return false }
            for start in 0...(bytes.count - word.count)
            where lowercase(bytes[start]) == first && matches(word, in: bytes, at: start) {
                let end = start + word.count
                if end < bytes.count, kind(of: bytes, at: end).0 == .word { continue }
                var before = start - 1
                while before > 0, bytes[before] & 0xC0 == 0x80 { before -= 1 }
                if before < 0 || kind(of: bytes, at: before).0 != .word { return true }
            }
            return false
        }
    }

    static func letterHash(of text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func add(_ value: UInt64) { hash = (hash ^ value) &* 0x0000_0100_0000_01b3 }
        guard text.utf8.allSatisfy({ $0 < 128 }) else {
            let plain = text.lowercased().decomposedStringWithCanonicalMapping
            for scalar in plain.unicodeScalars
            where scalar.properties.isAlphabetic
                || scalar.properties.numericType != nil
            {
                add(UInt64(scalar.value))
            }
            return hash
        }
        for byte in text.utf8 where ascii(byte) == .word { add(UInt64(lowercase(byte))) }
        return hash
    }

    static func lineHashes(in text: String) -> Set<UInt64> {
        var text = text
        return text.withUTF8 { bytes in
            var found: Set<UInt64> = []
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            var length = 0
            var pending = 0
            for index in 0...bytes.count {
                let byte = index < bytes.count ? bytes[index] : 10
                if byte == 10 || byte == 13 {
                    if length > 0 { found.insert(hash) }
                    hash = 0xcbf2_9ce4_8422_2325
                    length = 0
                    pending = 0
                } else if byte == 32 || byte == 9 {
                    pending = length > 0 ? 1 : 0
                } else {
                    if pending > 0 { hash = (hash ^ 32) &* 0x0000_0100_0000_01b3 }
                    pending = 0
                    hash = (hash ^ UInt64(lowercase(byte))) &* 0x0000_0100_0000_01b3
                    length += 1
                }
            }
            return found
        }
    }

    @inline(__always)
    private static func ascii(_ byte: UInt8) -> Kind {
        let letter = byte | 32
        if letter >= 97 && letter <= 122 || byte >= 48 && byte <= 57 { return .word }
        if byte >= 10 && byte <= 13 { return .newline }
        return byte == 32 || byte == 9 ? .space : .symbol
    }
}

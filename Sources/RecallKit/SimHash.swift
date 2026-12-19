public enum SimHash {
    public static func of(_ text: String) -> UInt64? {
        combine(plainWordHashes(text) ?? wordHashes(text))
    }

    public static func distance(_ left: UInt64, _ right: UInt64) -> Int {
        (left ^ right).nonzeroBitCount
    }

    static func wordHashes(_ text: String) -> [UInt64] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(fnv1a)
    }

    static func combine(_ hashes: [UInt64]) -> UInt64? {
        guard !hashes.isEmpty else { return nil }
        var planes: [UInt64] = []
        for word in hashes {
            var carry = mix(word)
            var plane = 0
            while carry != 0 {
                guard plane < planes.count else {
                    planes.append(carry)
                    break
                }
                (planes[plane], carry) = (planes[plane] ^ carry, planes[plane] & carry)
                plane += 1
            }
        }
        var result: UInt64 = 0
        for bit in 0..<64 {
            var ones = 0
            for (plane, bits) in planes.enumerated() {
                ones |= Int((bits >> UInt64(bit)) & 1) << plane
            }
            if ones * 2 > hashes.count {
                result |= UInt64(1) << UInt64(bit)
            }
        }
        return result
    }

    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    static func plainWordHashes(_ text: String) -> [UInt64]? {
        var text = text
        return text.withUTF8 { bytes in
            var hashes: [UInt64] = []
            var hash = offsetBasis
            var inWord = false
            for index in bytes.indices {
                let byte = bytes[index]
                let folded: UInt8
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                    folded = byte
                case UInt8(ascii: "A")...UInt8(ascii: "Z"):
                    folded = byte | 0x20
                case 0xC0... where !separatesWords(bytes[index...]):
                    return nil
                default:
                    if inWord {
                        hashes.append(hash)
                        hash = offsetBasis
                        inWord = false
                    }
                    continue
                }
                hash = (hash ^ UInt64(folded)) &* prime
                inWord = true
            }
            if inWord {
                hashes.append(hash)
            }
            return hashes
        }
    }

    private static func separatesWords(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        guard case .scalarValue(let scalar) = decoder.decode(&iterator) else { return false }
        let properties = scalar.properties
        switch properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
            .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol,
            .currencySymbol, .modifierSymbol, .otherSymbol, .spaceSeparator, .lineSeparator,
            .paragraphSeparator:
            return !properties.isAlphabetic && properties.numericType == nil
                && !properties.isGraphemeExtend && !properties.isEmojiModifier
                && !properties.changesWhenLowercased
        default:
            return false
        }
    }

    static func fnv1a(_ word: Substring) -> UInt64 {
        var hash = offsetBasis
        for byte in word.utf8 {
            hash = (hash ^ UInt64(byte)) &* prime
        }
        return hash
    }

    static func mix(_ value: UInt64) -> UInt64 {
        var hash = value
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        hash = hash &* 0xc4ce_b9fe_1a85_ec53
        hash ^= hash >> 33
        return hash
    }
}

import Foundation

public struct Redactor: Sendable {
    public let rules: [RedactionRule]

    public init(rules: [RedactionRule] = RedactionRule.builtIn) {
        self.rules = rules
    }

    public func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            result = apply(rule, to: result)
        }
        return result
    }

    public func redactURL(_ url: String) -> String {
        let escaped = redact(url)
        var current = escaped
        var masked = false
        for _ in 0..<3 {
            let decoded = Self.decodingEscapes(current)
            guard decoded != current else { break }
            current = redact(decoded)
            masked = masked || current != decoded
        }
        return masked ? current : escaped
    }

    static func decodingEscapes(_ text: String) -> String {
        let input = Array(text.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            let byte = input[index]
            if byte == UInt8(ascii: "%"), index + 2 < input.count,
                let high = hexValue(input[index + 1]), let low = hexValue(input[index + 2])
            {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(byte == UInt8(ascii: "+") ? UInt8(ascii: " ") : byte)
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        UInt8(String(UnicodeScalar(byte)), radix: 16)
    }

    private func apply(_ rule: RedactionRule, to text: String) -> String {
        let original = text as NSString
        let matches = rule.pattern.matches(
            in: text,
            range: NSRange(location: 0, length: original.length)
        )
        let output = NSMutableString(string: original)
        for match in matches.reversed() {
            let range = match.range(at: rule.secretGroup)
            guard range.location != NSNotFound else { continue }
            let candidate = original.substring(with: range)
            for part in rule.secretParts(candidate).reversed() {
                let inCandidate = NSRange(part, in: candidate)
                let inText = NSRange(
                    location: range.location + inCandidate.location,
                    length: inCandidate.length
                )
                output.replaceCharacters(in: inText, with: rule.mask)
            }
        }
        return output as String
    }
}

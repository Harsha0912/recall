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
        let bridged = original as String
        var secrets: [NSRange] = []
        var start = 0
        while start <= original.length,
            let match = rule.pattern.firstMatch(
                in: bridged,
                options: [.withTransparentBounds, .withoutAnchoringBounds],
                range: NSRange(location: start, length: original.length - start)
            )
        {
            let range = match.range(at: rule.secretGroup)
            let found = range.location != NSNotFound
            let next =
                found && rule.secretGroup > 0
                ? max(range.location, NSMaxRange(range) - Self.overlapWindow)
                : NSMaxRange(match.range)
            start = max(next, match.range.location + 1)
            guard found else { continue }
            let candidate = original.substring(with: range)
            for part in rule.secretParts(candidate) {
                let inCandidate = NSRange(part, in: candidate)
                secrets.append(
                    NSRange(
                        location: range.location + inCandidate.location,
                        length: inCandidate.length
                    )
                )
            }
        }
        let output = NSMutableString(string: text)
        for secret in Self.merged(secrets).reversed() {
            output.replaceCharacters(in: secret, with: rule.mask)
        }
        return output as String
    }

    private static let overlapWindow = 1_024

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location < NSMaxRange(last) {
                result[result.count - 1].length =
                    max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }
}

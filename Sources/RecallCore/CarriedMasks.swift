import Foundation

struct CarriedMasks {
    private struct Span {
        var range: NSRange
        let mask: String
    }

    private var spans: [Span] = []

    init(_ secrets: [Redactor.Secret], in text: String) {
        guard !secrets.isEmpty else { return }
        let source = text as NSString
        var found: [Span] = []
        var seen: Set<String> = []
        for secret in secrets where !secret.text.isEmpty && seen.insert(secret.text).inserted {
            var start = 0
            while start < source.length {
                let remaining = NSRange(location: start, length: source.length - start)
                let range = source.range(of: secret.text, options: [], range: remaining)
                guard range.location != NSNotFound else { break }
                found.append(Span(range: range, mask: secret.mask))
                start = NSMaxRange(source.rangeOfComposedCharacterSequence(at: range.location))
            }
        }
        for span in found.sorted(by: {
            if $0.range.location != $1.range.location {
                return $0.range.location < $1.range.location
            }
            return $0.range.length > $1.range.length
        }) {
            append(span)
        }
    }

    private mutating func append(_ span: Span) {
        if let last = spans.last, span.range.location < NSMaxRange(last.range) {
            spans[spans.count - 1].range = NSUnionRange(last.range, span.range)
        } else {
            spans.append(span)
        }
    }

    mutating func track(replacements: [NSRange], mask: String) {
        guard !spans.isEmpty, !replacements.isEmpty else { return }
        let length = mask.utf16.count
        var offset = 0
        var next = replacements[...]
        func position(_ index: Int, upper: Bool) -> Int {
            while let change = next.first, NSMaxRange(change) <= index {
                offset += length - change.length
                next.removeFirst()
            }
            if let change = next.first, change.location < index {
                return change.location + offset + (upper ? length : 0)
            }
            return index + offset
        }
        let original = spans
        spans = []
        for span in original {
            let start = position(span.range.location, upper: false)
            let end = position(NSMaxRange(span.range), upper: true)
            append(Span(range: NSRange(location: start, length: end - start), mask: span.mask))
        }
    }

    func applying(to text: String) -> String {
        guard !spans.isEmpty else { return text }
        let output = NSMutableString(string: text)
        for span in spans.reversed() {
            output.replaceCharacters(in: span.range, with: span.mask)
        }
        return output as String
    }
}

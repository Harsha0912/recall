import Foundation
import Testing

@testable import RecallCore

struct ChromeLinesScanTests {
    private func reference(_ texts: [String]) -> Set<String> {
        let recent = texts.suffix(200)
        guard recent.count >= 5 else { return [] }
        var counts: [String: Int] = [:]
        for text in recent {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.count < 40 }
            for line in Set(lines) {
                counts[line, default: 0] += 1
            }
        }
        return Set(counts.filter { Double($0.value) >= 0.6 * Double(recent.count) }.keys)
    }

    private func check(_ texts: [String]) {
        let actual = ChromeLines.detect(texts)
        let expected = reference(texts)
        #expect(Set(actual.map { Array($0.utf8) }) == Set(expected.map { Array($0.utf8) }))
    }

    @Test func trimmedBoundariesAndEmptyLines() {
        let label = String(repeating: "x", count: 39)
        let padding = String(repeating: " \t", count: 50)
        let paragraph = String(repeating: "word ", count: 2000)
        let text = "\r\n\t \n\rA B\tC\r\n\(padding)\(label)\(padding)\r\(label)x\n\(paragraph)\nEnd"
        let texts = Array(repeating: text, count: 5)
        check(texts)
        #expect(ChromeLines.detect(texts) == [label, "A B\tC", "End"])
    }

    @Test func mixedScriptsAndSeparators() {
        let family = String(repeating: "👨‍👩‍👧", count: 39)
        let labels = ["", " File ", "\u{a0}編集\u{3000}", "العربية", family, family + "a", "End"]
        for separator in ["\r", "\n", "\r\n", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
            check(Array(repeating: labels.joined(separator: separator), count: 5))
        }
        for byte in UInt8(0)...127 {
            let scalar = String(UnicodeScalar(byte))
            check(Array(repeating: "A\r\n\(scalar)B\(scalar)\nC\(scalar)D", count: 5))
        }
    }

    @Test func equivalentSpellingsKeepRepresentativeBytes() {
        for (a, b) in [("K", "\u{212a}"), ("é", "e\u{301}")] {
            for (first, second) in [(a, b), (b, a)] {
                check(["\(first)\r\n\(second)", second, first, "", ""])
                check(["\(first)\u{2028}\(second)", second, first, "", ""])
            }
        }
    }

    @Test func countsRecentDocumentsIncludingBlanks() {
        let texts =
            ["stale"] + Array(repeating: "hit\nstale\nstale", count: 119)
            + ["hit"] + Array(repeating: "", count: 80)
        check(texts)
        #expect(ChromeLines.detect(texts) == ["hit"])
        check(Array(texts.prefix(4)))
        check(Array(texts.prefix(5)))
    }

    @Test func generatedWindowsMatchOriginalSpellingsAndCounts() {
        let pieces = [
            "", " Search", "\tK", "\u{212A}", "€", "e\u{301}", "é", "\u{37E}", ";",
            "a\u{2028}a", "x\u{85}K", "\u{a0}", "x\u{2029}", "🧑🏼‍💻", "讀寫", "中文",
            "\u{600} K", "\u{200D}", "\u{1FEF}", "`", "x\n", "x\r", "\r\n",
            "\u{b}", "\u{c}", "\0", "\u{1c}", "a\u{7f}b", "a\u{3000} b", " \u{308}",
            String(repeating: "ü", count: 39), String(repeating: "英", count: 40),
        ]
        var seed: UInt64 = 63_319
        func draw(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 32) % UInt64(count))
        }
        for count in [4, 5, 6, 9, 10, 19, 63, 199, 200, 201, 219] {
            let limit = Int(ceil(0.6 * Double(min(200, count))))
            let values = (0..<count).map { n -> String in
                let label = pieces[draw(pieces.count)]
                let random = (0..<8).map { _ in pieces[draw(pieces.count)] }.joined()
                let boundary = n < count - limit ? "early" : "late"
                return [label, boundary, random, label, "\u{212a}", "K"].joined(separator: "\r\n")
            }
            check(values)
        }
    }
}

import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let pieces = [
    "a", "Z", " ", "é", "e\u{301}", "🎉", "👩‍👩‍👧‍👦", "🇺🇸", "日本", "\u{200D}", "\u{1B}[31m",
    "\u{1B}]0;title\u{07}", "\u{9B}2J", "\t", "\r\n", "\r", "\n", "\u{85}", "\u{2028}",
    "\u{2029}", "\u{202E}", "\u{2066}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{061C}",
]

private func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
    items[Int.random(in: 0..<items.count, using: &rng)]
}

private func text(_ rng: inout SeededGenerator, upTo count: Int = 12) -> String {
    (0..<Int.random(in: 0...count, using: &rng)).map { _ in
        Bool.random(using: &rng)
            ? pick(pieces, &rng)
            : String(Unicode.Scalar(UInt8.random(in: 0...0x9F, using: &rng)))
    }.joined()
}

private func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control || scalar.properties.isBidiControl
        || scalar == "\u{2028}" || scalar == "\u{2029}"
}

private func scalars(_ text: String) -> [Unicode.Scalar] {
    Array(text.unicodeScalars)
}

@Test(arguments: 1...200) func terminalCleanKeepsOnlySafeScalarsInOrder(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let input = text(&rng, upTo: 30)
    let cleaned = TerminalText.clean(input)
    let kept = scalars(input).filter { !isUnsafe($0) && $0 != " " }
    #expect(!cleaned.unicodeScalars.contains(where: isUnsafe), "\(input.debugDescription)")
    #expect(scalars(TerminalText.clean(cleaned)) == scalars(cleaned), "\(input.debugDescription)")
    #expect(scalars(cleaned).filter { $0 != " " } == kept, "\(input.debugDescription)")
}

@Test(arguments: 1...200) func captureLogLineHasNoUnsafeScalars(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 0),
        appName: text(&rng),
        bundleID: text(&rng),
        windowTitle: text(&rng),
        url: text(&rng),
        text: text(&rng),
        source: .ocr
    )
    let outcomes: [CaptureOutcome] = [
        .saved(moment), .updated(moment), .excluded(.blockedHost(text(&rng))),
    ]
    for outcome in outcomes {
        #expect(!outcome.logLine.unicodeScalars.contains(where: isUnsafe), "\(outcome)")
    }
}

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    return calendar
}()

@Test(arguments: 1...200) func digestInputStaysWithinItsBudget(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let moments = (0..<Int.random(in: 0...6, using: &rng)).map { _ in
        Moment(
            timestamp: Date(timeIntervalSince1970: .random(in: 0...86_400, using: &rng)),
            appName: text(&rng),
            bundleID: "app",
            windowTitle: text(&rng, upTo: 40),
            text: "",
            source: .ocr
        )
    }
    let limit = Int.random(in: 0...150, using: &rng)
    let digest = DigestInput.text(for: moments, calendar: utc, maximumCharacters: limit)
    let input = moments.map { [$0.appName, $0.windowTitle] }
    #expect(digest.count <= limit, "\(limit) \(input)")
    #expect(
        !digest.unicodeScalars.contains { $0 != "\n" && isUnsafe($0) },
        "\(limit) \(input)"
    )
}

private func screenLines(_ rng: inout SeededGenerator) -> [String] {
    var lines: [String] = []
    let count = Int.random(in: 2...6, using: &rng)
    while lines.count < count {
        let line = longer("", &rng) + longer("", &rng)
        if !lines.contains(line) {
            lines.append(line)
        }
    }
    return lines
}

private func screenText(_ lines: [String], _ rng: inout SeededGenerator) -> String {
    lines.map { $0 + pick(["\n", "\r\n", "\n\n", "\n  ", "\u{2028}"], &rng) }.joined()
}

private func longer(_ line: String, _ rng: inout SeededGenerator) -> String {
    line + (0...Int.random(in: 0...2, using: &rng)).map { _ in pick(["a", "b"], &rng) }.joined()
}

@Test(arguments: 1...200) func mergeNeverDropsAScrolledAwayLine(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let old = screenLines(&rng)
    let removed = Set(old.dropLast().filter { _ in Bool.random(using: &rng) })
    let kept = removed.isEmpty ? Array(old.dropFirst()) : old.filter { !removed.contains($0) }
    let added = (0..<Int.random(in: 0...3, using: &rng)).map { _ in longer(pick(old, &rng), &rng) }
    let new = kept + added.filter { !old.contains($0) }
    let oldText = screenText(old, &rng)
    let newText = screenText(new, &rng)
    #expect(
        !MomentMerge.keepsEveryLine(old: oldText, new: newText),
        "\(oldText.debugDescription) -> \(newText.debugDescription)"
    )
}

@Test(arguments: 1...200) func mergeKeepsTextThatOnlyGrows(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let old = screenLines(&rng)
    var new = old
    let index = Int.random(in: 0..<old.count, using: &rng)
    let grown = longer(old[index], &rng)
    if !old.contains(grown) {
        new[index] = grown
    }
    new += (0..<Int.random(in: 0...3, using: &rng)).map { _ in longer(pick(old, &rng), &rng) }
    let oldText = screenText(old, &rng)
    let newText = screenText(new, &rng)
    #expect(
        MomentMerge.keepsEveryLine(old: oldText, new: newText),
        "\(oldText.debugDescription) -> \(newText.debugDescription)"
    )
}

private let linePieces = [
    "a", "日本", "é", "e\u{301}", "\u{301}", " \u{301}", "\u{0600}", "\u{0E33}", "\u{200D}",
    "\u{200B}", "\u{FEFF}", "\u{1F3FD}", "🇺🇸", "👩‍👩‍👧‍👦", " ", "\t", "\u{A0}", "\u{3000}",
    "\u{2009}", "\u{1680}", "\u{0B}", "\u{0C}", "\r", "\n", "\r\n", "\u{85}", "\u{2028}",
    "\u{2029}",
]

@Test(arguments: 1...300) func screenLinesFollowCharacterLineBreaksAndTrimming(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let screen = (0..<Int.random(in: 0...40, using: &rng)).map { _ in pick(linePieces, &rng) }
        .joined()
    var seen = Set<String>()
    let expected = screen.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && seen.insert($0).inserted }
        .joined(separator: "\n")
    let found = MomentMerge.newLines(in: screen, besides: [])
    #expect(
        Array(found.unicodeScalars) == Array(expected.unicodeScalars),
        "\(screen.debugDescription)"
    )
}

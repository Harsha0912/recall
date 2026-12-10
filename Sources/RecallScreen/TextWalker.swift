import Foundation

/// Collects the visible text under one accessibility node, within limits.
///
/// It reads text elements' values, headings' and links' titles and images'
/// labels. It skips password fields completely, including everything inside
/// them, and drops strings it has already seen so repeated labels count once.
public struct TextWalker {
    public var limits: TextWalkLimits
    /// Returns the current time. Tests pass a fake clock to test the time limit.
    var now: () -> ContinuousClock.Instant

    public init(limits: TextWalkLimits = .standard) {
        self.init(limits: limits, now: { ContinuousClock.now })
    }

    init(limits: TextWalkLimits, now: @escaping () -> ContinuousClock.Instant) {
        self.limits = limits
        self.now = now
    }

    /// The text under `root`, one string per line, in reading order.
    public func collectText<Node: AccessibilityNode>(from root: Node) -> String {
        var state = WalkState(deadline: now() + limits.maxDuration)
        visit(root, depth: 0, state: &state)
        return state.lines.joined(separator: "\n")
    }

    private struct WalkState {
        let deadline: ContinuousClock.Instant
        var lines: [String] = []
        var seen: Set<String> = []
        var nodeCount = 0
        var characterCount = 0
        var isFull = false
    }

    private func visit<Node: AccessibilityNode>(_ node: Node, depth: Int, state: inout WalkState) {
        if state.isFull || depth > limits.maxDepth {
            return
        }
        if state.nodeCount >= limits.maxNodes || now() >= state.deadline {
            state.isFull = true
            return
        }
        state.nodeCount += 1

        // Check before reading anything else, so a password is never read.
        if node.isSecureTextField {
            return
        }
        if let text = visibleText(of: node) {
            add(text, to: &state)
        }
        for child in node.children {
            visit(child, depth: depth + 1, state: &state)
        }
    }

    /// The one string worth keeping from this node, if any.
    private func visibleText<Node: AccessibilityNode>(of node: Node) -> String? {
        switch node.role {
        case AccessibilityRole.staticText, AccessibilityRole.textField,
            AccessibilityRole.textArea, AccessibilityRole.comboBox:
            return node.value
        case AccessibilityRole.heading, AccessibilityRole.link:
            return node.title
        case AccessibilityRole.image:
            return node.label
        default:
            return nil
        }
    }

    private func add(_ rawText: String, to state: inout WalkState) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || state.seen.contains(text) {
            return
        }
        state.seen.insert(text)

        let room = limits.maxCharacters - state.characterCount
        if text.count > room {
            if let cut = Self.cutAtWordBoundary(text, maxLength: room) {
                state.lines.append(cut)
            }
            state.characterCount = limits.maxCharacters
        } else {
            state.lines.append(text)
            state.characterCount += text.count
        }
        // The next line, which the cap leaves out, could hold the rest of a
        // card number or a private key's END line, so trim what the redactor
        // could no longer recognize without it.
        if state.characterCount >= limits.maxCharacters {
            Self.dropTrailingDigits(from: &state.lines)
            Self.dropUnfinishedKeyTail(from: &state.lines)
            state.isFull = true
        }
    }

    /// The longest start of `text` that fits in `maxLength` and ends at a space
    /// or line break, or nil if no space falls inside that length.
    ///
    /// Cutting mid-word could split a card number or key in half, and the
    /// redactor would then miss both halves, so the partial word is dropped.
    static func cutAtWordBoundary(_ text: String, maxLength: Int) -> String? {
        guard maxLength > 0 else {
            return nil
        }
        // The character right after the cut tells whether the cut is between
        // words, so look one character past the room.
        let window = text.prefix(maxLength + 1)
        guard let space = window.lastIndex(where: \.isWhitespace) else {
            return nil
        }
        let kept = text[..<space].trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }

    /// Removes the body of a private key from the end of the text when the cap
    /// left out its END line or cut that line short.
    ///
    /// The redactor finds a key whose BEGIN line scrolled off only by the
    /// whole END line below it, so without that line the base64 body would be
    /// stored as it is. A cut END line is dropped, then the run of base64
    /// lines above it from the first line as long as a key line. Short words
    /// alone on a line above that, such as "Inbox", look like base64 too and
    /// stay. The one exception is the line right above a cut END line: that
    /// is the key's last line, which is often short, so it goes too. An END
    /// line may be indented, quoted or list-marked, as in a YAML file or a
    /// reply.
    static func dropUnfinishedKeyTail(from lines: inout [String]) {
        // One entry can hold many lines, such as a text area's value.
        var rows = lines.joined(separator: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var end = rows.endIndex
        var endLineWasCut = false
        let lastRow = rows.last.map(withoutLineMarkers) ?? ""
        // A cut can also land between a quote marker and `-----END`, leaving
        // a bare `>` row. Any quoted line cut there looks the same, so it
        // counts as a left-out END line: the short line above it stays. The
        // same goes for a bare list marker such as `*`, whose space was cut.
        let lastRowIsMarkerOnly =
            lastRow.isEmpty && rows.last?.contains(">") == true
            || listMarkerLength(Substring(lastRow + " ")) != nil
        if lastRow.hasPrefix("-----END") && !lastRow.hasSuffix("-----") {
            end -= 1
            endLineWasCut = true
        } else if lastRowIsMarkerOnly {
            end -= 1
        }
        var start = end
        while start > rows.startIndex, isKeyBodyLine(rows[start - 1]) {
            start -= 1
        }
        let isKeyLength = { (row: Substring) in withoutLineMarkers(row).count >= 40 }
        if let firstKeyLine = rows[start..<end].firstIndex(where: isKeyLength) {
            end = firstKeyLine
        } else if endLineWasCut && start < end {
            end -= 1
        }
        if end == rows.endIndex {
            return
        }
        rows.removeSubrange(end...)
        let kept = rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        lines = kept.isEmpty ? [] : [kept]
    }

    private static func isKeyBodyLine(_ line: Substring) -> Bool {
        let trimmed = withoutLineMarkers(line)
        return !trimmed.isEmpty && trimmed.allSatisfy(isBase64Character)
    }

    /// `line` without the indentation, `> ` quote markers and list markers
    /// (`- `, `* `, `+ `, `1. `) at its start or the spaces at its end, the
    /// same decoration the private key rule accepts around a key line. Spaces
    /// include no-break spaces, which an indented key on a web page may use.
    private static func withoutLineMarkers(_ line: Substring) -> Substring {
        var rest = line
        while let first = rest.first {
            if first.isWhitespace || first == ">" {
                rest = rest.dropFirst()
            } else if let markerLength = listMarkerLength(rest) {
                rest = rest.dropFirst(markerLength)
            } else {
                break
            }
        }
        while rest.last?.isWhitespace == true {
            rest = rest.dropLast()
        }
        return rest
    }

    /// The length of the list marker and its space at the start of `line`,
    /// or nil if there is none.
    private static func listMarkerLength(_ line: Substring) -> Int? {
        let marker = line.prefix(while: { $0 != " " })
        guard line.dropFirst(marker.count).first == " " else {
            return nil
        }
        let digits = marker.dropLast()
        let isNumbered =
            marker.last == "." && (1...3).contains(digits.count)
            && digits.allSatisfy { $0.isASCII && $0.isNumber }
        return ["-", "*", "+"].contains(marker) || isNumbered ? marker.count + 1 : nil
    }

    private static func isBase64Character(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "+/=".contains(character))
    }

    /// Removes whole words made only of digits, dots and dashes from the end
    /// of the text, even across lines, after the text reached the cap.
    ///
    /// The card redactor joins digit groups split by spaces, dots, dashes and
    /// line breaks, so a cut between groups can still leave 12 digits of a
    /// 16-digit card, too few for the redactor to catch. A checkout form with
    /// one box per line has the same problem when the last box does not fit.
    /// Only whole words go, so a key ending in digits or a private key's
    /// `-----` end marker stays intact for its own redaction rule. The one
    /// exception is a card number glued to the last word, see
    /// `startOfGluedNumber(in:)`.
    static func dropTrailingDigits(from lines: inout [String]) {
        while let last = lines.popLast() {
            var text = Substring(last)
            while true {
                while text.last?.isWhitespace == true {
                    text.removeLast()
                }
                var wordStart = text.startIndex
                if let space = text.lastIndex(where: \.isWhitespace) {
                    wordStart = text.index(after: space)
                }
                let word = text[wordStart...]
                if word.isEmpty {
                    break
                }
                if !word.allSatisfy(isCardNumberCharacter) {
                    text = text[..<startOfGluedNumber(in: word)]
                    break
                }
                text = text[..<wordStart]
            }
            if !text.isEmpty {
                lines.append(String(text))
                return
            }
        }
    }

    /// Where a card number glued to the end of `word` starts, or the end of
    /// `word` if there is none.
    ///
    /// The card redactor also finds a number glued to a label, such as
    /// `Card:4111-1111-1111-1111`, so a cut after its third group leaves 12
    /// digits it cannot catch. The run of digits, dots and dashes at the end
    /// of the word counts as a card number when a symbol such as `:`, `#` or
    /// `(` comes right before it. A key ending in digits (`AKIA…123456`) or in
    /// `KEY-----` has a letter there, so it stays whole. `_`, `+`, `~` and `@`
    /// are not symbols here, because keys, tokens and URLs use them:
    /// `user:pass@10.0.0.1` must keep its host for the URL rule.
    ///
    /// After `=` or `/` the run counts only when it joins digit groups with a
    /// dot or dash and holds at least 10 digits, as in `Card=4111-1111-1111-`,
    /// and then the whole word goes. Tokens use `=` and `/`, and some also use
    /// dots and dashes: cutting only the run of `Bearer abcdef/1234-5678-90`
    /// would leave a token start too short for its rule. A shorter run such as
    /// the `1234-5678` in `Bearer AbCdEfGh/1234-5678` stays. Ten digits is the
    /// most an Amex number cut after its second group leaves.
    static func startOfGluedNumber(in word: Substring) -> Substring.Index {
        guard let beforeRun = word.lastIndex(where: { !isCardNumberCharacter($0) }) else {
            return word.startIndex
        }
        let runStart = word.index(after: beforeRun)
        let run = word[runStart...]
        let previous = word[beforeRun]
        if previous == "=" || previous == "/" {
            let digitCount = run.filter(isDigit).count
            return joinsDigitGroups(run) && digitCount >= 10 ? word.startIndex : word.endIndex
        }
        let followsSymbol =
            !previous.isLetter && !previous.isNumber && !"_+~@".contains(previous)
        if followsSymbol && run.contains(where: isDigit) {
            return runStart
        }
        return word.endIndex
    }

    /// Whether `run` has a digit, then a dot or dash, then another digit.
    private static func joinsDigitGroups(_ run: Substring) -> Bool {
        var sawDigit = false
        var sawSeparatorAfterDigit = false
        for character in run {
            if isDigit(character) {
                if sawSeparatorAfterDigit {
                    return true
                }
                sawDigit = true
            } else if sawDigit {
                sawSeparatorAfterDigit = true
            }
        }
        return false
    }

    private static func isDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }

    private static func isCardNumberCharacter(_ character: Character) -> Bool {
        character == "." || character == "-" || isDigit(character)
    }
}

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
        // card number, so trim a number left at the end.
        if state.characterCount >= limits.maxCharacters {
            Self.dropTrailingDigits(from: &state.lines)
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

    /// Removes whole words made only of digits, dots and dashes from the end
    /// of the text, even across lines, after the text reached the cap.
    ///
    /// The card redactor joins digit groups split by spaces, dots, dashes and
    /// line breaks, so a cut between groups can still leave 12 digits of a
    /// 16-digit card, too few for the redactor to catch. A checkout form with
    /// one box per line has the same problem when the last box does not fit.
    /// Only whole words go, so a key ending in digits or a private key's
    /// `-----` end marker stays intact for its own redaction rule.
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
                if word.isEmpty || !word.allSatisfy(isCardNumberCharacter) {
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

    private static func isCardNumberCharacter(_ character: Character) -> Bool {
        character == "." || character == "-" || ("0"..."9").contains(character)
    }
}

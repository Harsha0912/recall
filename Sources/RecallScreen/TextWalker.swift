import Foundation
import RecallCore

public struct TextWalker {
    public typealias Walk = (text: String, stoppedEarly: Bool)

    public var limits: TextWalkLimits
    var now: () -> ContinuousClock.Instant

    public init(limits: TextWalkLimits = .standard) {
        self.init(limits: limits, now: { ContinuousClock.now })
    }

    init(limits: TextWalkLimits, now: @escaping () -> ContinuousClock.Instant) {
        self.limits = limits
        self.now = now
    }

    public func collectText<Node: AccessibilityNode>(from root: Node) -> String {
        walkText(from: root).text
    }

    public func walkText<Node: AccessibilityNode>(from root: Node) -> Walk {
        var state = WalkState(deadline: now() + limits.maxDuration)
        visit(root, depth: 0, state: &state)
        return (Self.finishedText(of: state), state.stoppedEarly)
    }

    func browserText<Node: AccessibilityNode>(
        from root: Node,
        address: String,
        verification: BrowserReadCounts? = nil
    ) -> (
        walk: Walk, canReadEmptyDocument: Bool, interfaceOnly: Bool
    ) {
        var state = WalkState(address: address, deadline: now() + limits.maxDuration)
        if verification != nil { state.events = [] }
        visit(root, depth: 0, state: &state)
        let complete = !state.isFull && !state.uncertain && now() < state.deadline
        let empty = !state.hasDocumentText
        if let verification, let events = state.events {
            verification.record(.walk)
            if (state.isFull || (!complete && !state.uncertain)) && !events.contains(.limit) {
                verification.record(.limit)
            }
            if !state.sawWebArea {
                verification.record(.interfaceOnly)
            } else if !empty {
                verification.record(.document)
            } else if complete {
                verification.record(.empty)
            }
            for event in events { verification.record(event) }
        }
        return (
            (Self.finishedText(of: state), !complete || !state.sawWebArea || empty),
            complete && state.sawWebArea && empty,
            complete && !state.sawWebArea
        )
    }

    private struct WalkState {
        var address: String?
        var events: Set<BrowserReadCounts.Event>?
        var uncertain = false
        var sawWebArea = false
        var hasDocumentText = false
        let deadline: ContinuousClock.Instant
        var lines: [String] = []
        var seen: Set<String> = []
        var repeats: [Repeat] = []
        var nodeCount = 0
        var characterCount = 0
        var isFull = false
        var stoppedEarly = false
        var gaps: [Gap] = []
        var end = End.whole

        mutating func markGap() {
            let gap = Gap(line: lines.count, repeats: repeats.count)
            if gaps.last != gap { gaps.append(gap) }
        }
    }

    private static func finishedText(of state: WalkState) -> String {
        let (lines, gaps) = restoring(
            state.repeats,
            gaps: state.gaps,
            isCut: state.end != .whole,
            in: state.lines
        )
        return finishedText(lines, gaps: gaps, end: state.end)
    }

    private func visit<Node: AccessibilityNode>(
        _ node: Node,
        depth: Int,
        inDocument: Bool = false,
        inToolbar: Bool = false,
        above: String? = nil,
        state: inout WalkState
    ) {
        if state.isFull { return }
        if depth > limits.maxDepth {
            state.events?.insert(.limit)
            state.uncertain = true
            state.stoppedEarly = true
            state.markGap()
            return
        }
        if state.nodeCount >= limits.maxNodes || now() >= state.deadline {
            state.isFull = true
            state.stoppedEarly = true
            state.end = .betweenRows
            return
        }
        state.nodeCount += 1

        let (role, isSecure, listed) = node.readNode()
        if isSecure {
            state.events?.insert(.protectedOrFailedRole)
            state.uncertain = true
            if role == nil { state.markGap() }
            return
        }
        let text: String?
        var addressField = false
        if state.address != nil, !inDocument, role == AccessibilityRole.textField {
            if inToolbar {
                addressField = true
                text = node.value
            } else {
                let field = node.readInterfaceField()
                guard let label = field.label, !label.isEmpty, let value = field.value else {
                    state.events?.insert(.field)
                    state.uncertain = true
                    state.markGap()
                    return
                }
                addressField = BrowserURLReader.addressBarLabels.contains(label)
                text = value
            }
        } else {
            let read = visibleText(of: node, role: role)
            text = read?.text
            if read == .failed { state.markGap() }
            if read != nil, text == nil {
                state.uncertain = true
                state.events?.insert(.missingValue)
            }
        }
        if let address = state.address, addressField, text != address {
            let secure = address.hasPrefix("https://") && text == String(address.dropFirst(8))
            let loopback =
                address.hasPrefix("http://127.0.0.1:")
                && URL(string: address)?.host() == "127.0.0.1"
                && text == String(address.dropFirst(7))
            guard secure || loopback else {
                state.events?.insert(.addressConflict)
                state.uncertain = true
                return
            }
        }
        if let text {
            add(text, above: above, to: &state)
        }
        let shown = text ?? above
        guard let address = state.address else {
            if listed == nil { state.markGap() }
            for child in listed ?? [] {
                visit(child, depth: depth + 1, above: shown, state: &state)
            }
            return
        }
        if role == nil || (depth == 0 && role != "AXWindow") {
            state.events?.insert(.missingRole)
            state.uncertain = true
            return
        }
        if inDocument, let text, text.contains(where: { !$0.isWhitespace }) {
            state.hasDocumentText = true
            if role == AccessibilityRole.staticText { state.events?.insert(.staticText) }
        }
        let web = role == AccessibilityRole.webArea
        let children: [Node]?
        if web {
            guard !state.sawWebArea else {
                state.events?.insert(.multipleAreas)
                state.uncertain = true
                return
            }
            state.sawWebArea = true
            let area = node.readWebArea()
            guard !inToolbar, area.url == .value(address) else {
                if area.url == .failed {
                    state.events?.insert(.areaReadFailed)
                    state.markGap()
                } else if area.url == .missing {
                    state.events?.insert(.areaMissingAddress)
                } else {
                    state.events?.insert(.areaConflict)
                }
                state.uncertain = true
                return
            }
            children = area.children
        } else {
            children = listed
        }
        guard let children else {
            state.events?.insert(.childrenFailed)
            state.uncertain = true
            state.markGap()
            return
        }
        for child in children {
            if state.isFull { break }
            visit(
                child,
                depth: depth + 1,
                inDocument: inDocument || web,
                inToolbar: inToolbar || role == AccessibilityRole.toolbar,
                above: shown,
                state: &state
            )
        }
    }

    private func visibleText<Node: AccessibilityNode>(
        of node: Node,
        role: String?
    ) -> AttributeRead? {
        switch role {
        case AccessibilityRole.staticText, AccessibilityRole.textField,
            AccessibilityRole.textArea, AccessibilityRole.comboBox:
            node.valueRead
        case AccessibilityRole.heading, AccessibilityRole.link:
            node.titleRead
        case AccessibilityRole.image:
            node.labelRead
        default:
            nil
        }
    }

    private func add(_ rawText: String, above: String?, to state: inout WalkState) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return
        }
        if state.seen.contains(text) {
            if text != above?.trimmingCharacters(in: .whitespacesAndNewlines) {
                state.repeats.append(Repeat(index: state.lines.count, text: text))
            }
            return
        }

        let room = limits.maxCharacters - state.characterCount
        guard text.count > room else {
            state.seen.insert(text)
            state.lines.append(text)
            state.characterCount += text.count
            return
        }
        let (kept, belowKey) = Self.wholeRows(of: text, fitting: room)
        if let kept { state.lines.append(kept) }
        state.end = .inRow(belowKey: belowKey)
        state.isFull = true
        state.stoppedEarly = true
    }

    static func dropUnfinishedKeyTail(from lines: inout [String]) {
        var rows = lines.joined(separator: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var end = rows.endIndex
        var endLineWasCut = false
        let lastRow = rows.last.map(withoutLineMarkers) ?? ""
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
        let isLongRow = { (row: Substring) in withoutLineMarkers(row).count >= 40 }
        if let firstKeyLine = rows[start..<end].firstIndex(where: isLongRow) {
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

    static func isKeyLength(_ line: Substring) -> Bool {
        let row = withoutLineMarkers(line)
        return row.count >= 40 || (row.count >= 20 && SecretChecks.looksRandom(String(row)))
    }

    static func isKeyBodyLine(_ line: Substring) -> Bool {
        let trimmed = withoutLineMarkers(line)
        return !trimmed.isEmpty && trimmed.allSatisfy(isBase64Character)
    }

    static func withoutLineMarkers(_ line: Substring) -> Substring {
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
}

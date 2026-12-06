import Foundation

public struct TextWalker {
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

        let role = node.role
        if node.isSecureTextField(role: role) {
            return
        }
        if let text = visibleText(of: node, role: role) {
            add(text, to: &state)
        }
        for child in node.children {
            visit(child, depth: depth + 1, state: &state)
        }
    }

    private func visibleText<Node: AccessibilityNode>(of node: Node, role: String?) -> String? {
        switch role {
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
        if text.count >= room {
            state.lines.append(String(text.prefix(room)))
            state.characterCount = limits.maxCharacters
            state.isFull = true
            return
        }
        state.lines.append(text)
        state.characterCount += text.count
    }
}

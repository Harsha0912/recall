import AppKit
import ApplicationServices
import Foundation

@testable import RecallScreen

enum Rush {
    static func rangeValue(_ node: AXElementNode, _ name: String) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, name as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        let boxed = unsafeDowncast(value, to: AXValue.self)
        return AXValueGetValue(boxed, .cfRange, &range) ? range : nil
    }

    static func text(_ node: AXElementNode, _ range: CFRange) -> String? {
        var wanted = range
        guard let boxed = AXValueCreate(.cfRange, &wanted) else { return nil }
        var value: CFTypeRef?
        let name = kAXStringForRangeParameterizedAttribute as CFString
        let result = AXUIElementCopyParameterizedAttributeValue(node.element, name, boxed, &value)
        return result == .success ? value as? String : nil
    }

    static func visible(_ node: AXElementNode) -> String? {
        rangeValue(node, kAXVisibleCharacterRangeAttribute).flatMap { text(node, $0) }
    }

    static func backward(_ node: AXElementNode, limit: Int = 50_000) -> String? {
        guard let shown = rangeValue(node, kAXVisibleCharacterRangeAttribute) else { return nil }
        let end = shown.location + shown.length
        let start = max(0, min(shown.location, end - limit))
        return text(node, CFRange(location: start, length: end - start))
    }

    static func numbers(_ text: String?) -> Set<Int> {
        var found: Set<Int> = []
        for line in (text ?? "").split(whereSeparator: \.isNewline) where line.hasPrefix("L") {
            let digits = line.dropFirst().prefix { $0.isNumber }
            if digits.count == 8, let number = Int(digits) { found.insert(number) }
        }
        return found
    }

    static func run(_ label: String, seconds: Double) async throws {
        guard AccessibilityReader.isTrusted else { return say("rush \(label): NOT ALLOWED") }
        var left = 300
        guard let window = Reads.front(), let area = Reads.find("AXTextArea", in: window, left: &left)
        else { return say("rush \(label): no text area") }
        var kept: [String: Set<Int>] = ["today": [], "visible": [], "backward": []]
        var spent: [String: [Double]] = [:]
        var first = Int.max
        var newest = 0
        let begin = ContinuousClock.now
        var tick = 0
        while (ContinuousClock.now - begin) / .seconds(1) < seconds {
            for way in ["visible", "backward", "today"] {
                let start = ContinuousClock.now
                let read: String?
                switch way {
                case "visible": read = visible(area)
                case "backward": read = backward(area)
                default: read = TextWalker().collectText(from: window)
                }
                spent[way, default: []].append((ContinuousClock.now - start) / .milliseconds(1))
                let seen = numbers(read)
                kept[way]?.formUnion(seen)
                if way == "visible" {
                    if tick == 0 { first = seen.min() ?? 0 }
                    newest = max(newest, seen.max() ?? 0)
                }
            }
            tick += 1
            try await Task.sleep(until: begin + .seconds(tick * 2), clock: .continuous)
        }
        let total = max(1, newest - first + 1)
        for way in ["today", "visible", "backward"] {
            let inside = (kept[way] ?? []).filter { $0 >= first && $0 <= newest }.count
            let share = f(Double(inside) / Double(total) * 100, 1)
            say("rush \(label) \(way): lines \(inside) of \(total) share \(share) ms \(spread(spent[way] ?? [], 1))")
        }
    }
}

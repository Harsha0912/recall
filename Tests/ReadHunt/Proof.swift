import AppKit
import ApplicationServices
import Foundation
import RecallCore

@testable import RecallScreen

enum Proof {
    static func visible(_ window: AXElementNode) -> String? {
        var left = 300
        if let area = Reads.find("AXTextArea", in: window, left: &left) {
            var value: CFTypeRef?
            let name = kAXVisibleCharacterRangeAttribute as CFString
            guard AXUIElementCopyAttributeValue(area.element, name, &value) == .success,
                let value, CFGetTypeID(value) == AXValueGetTypeID()
            else { return nil }
            var text: CFTypeRef?
            let asked = kAXStringForRangeParameterizedAttribute as CFString
            let result = AXUIElementCopyParameterizedAttributeValue(area.element, asked, value, &text)
            return result == .success ? text as? String : nil
        }
        left = 300
        guard let table = Reads.find("AXTable", in: window, left: &left) else { return nil }
        let rows = table.nodes(kAXVisibleRowsAttribute)
        return rows.map { TextWalker().collectText(from: $0) }.joined(separator: "\n")
    }

    static func cost(_ label: String, _ way: String, _ read: () throws -> String?) throws {
        let before = try Machine.read()
        let own = Usage.of()
        let begin = ContinuousClock.now
        var text: String?
        for _ in 0..<20 { text = try read() }
        let wall = (ContinuousClock.now - begin) / .milliseconds(1) / 20
        let mine = (Usage.of().cpu - own.cpu) * 1_000 / 20
        let after = try Machine.read()
        var theirs = 0.0
        for (pid, entry) in after where Machine.isRead(entry.name) || entry.name == "Terminal" {
            theirs += entry.cpu - (before[pid]?.cpu ?? 0)
        }
        let numbers = "wall_ms \(f(wall, 2)) self_ms \(f(mine, 2)) app_ms \(f(theirs * 50, 2))"
        let first = text?.contains("FIRSTMARK") ?? false
        let last = text?.contains("LASTMARK") ?? false
        say("proof \(label) \(way): chars \(text?.count ?? -1) has_top \(first) has_on_screen \(last) \(numbers)")
    }

    static func run(_ label: String) throws {
        guard AccessibilityReader.isTrusted else { return say("proof \(label): NOT ALLOWED") }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        say("proof \(label): front \(app)")
        let reader = AccessibilityReader()
        try cost(label, "today") { try reader.snapshot()?.text }
        guard let window = Reads.front() else { return say("proof \(label): no window") }
        try cost(label, "on_screen") { visible(window) }
    }
}

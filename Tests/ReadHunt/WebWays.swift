import AppKit
import ApplicationServices
import Foundation

@testable import RecallScreen

enum WebWays {
    static func search(_ area: AXElementNode, key: String) -> [AXElementNode]? {
        let asked: [String: Any] = [
            "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false,
            "AXResultsLimit": 2_000, "AXSearchKey": key, "AXVisibleOnly": true,
        ]
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            area.element, "AXUIElementsForSearchPredicate" as CFString, asked as CFDictionary, &value
        )
        guard result == .success, let found = value as? [AXUIElement] else { return nil }
        return found.map(AXElementNode.bounded)
    }

    static func visibleOnly(_ area: AXElementNode) -> (String, Int)? {
        guard let nodes = search(area, key: "AXStaticTextSearchKey") else { return nil }
        var lines: [String] = []
        for node in nodes {
            let read = node.readNode()
            guard !read.isSecure, read.role == "AXStaticText", let text = node.value else { continue }
            lines.append(text)
        }
        return (lines.joined(separator: "\n"), nodes.count)
    }

    static func framed(
        _ node: AXElementNode, _ screen: CGRect, _ lines: inout [String], _ asked: inout Int, depth: Int
    ) {
        guard depth < 60, asked < 4_000 else { return }
        asked += 1
        let read = node.readNode()
        guard !read.isSecure else { return }
        if read.role == "AXStaticText", let text = node.value { lines.append(text) }
        let children = read.children ?? []
        guard children.count > 40 else {
            for child in children { framed(child, screen, &lines, &asked, depth: depth + 1) }
            return
        }
        var low = 0
        var high = children.count
        while low < high {
            let middle = (low + high) / 2
            asked += 1
            guard let frame = children[middle].frame else { return }
            if frame.maxY < screen.minY { low = middle + 1 } else { high = middle }
        }
        for child in children[low...] {
            asked += 1
            guard let frame = child.frame, frame.minY <= screen.maxY else { break }
            framed(child, screen, &lines, &asked, depth: depth + 1)
        }
    }

    static func run(_ label: String) throws {
        guard AccessibilityReader.isTrusted else { return say("ways \(label): NOT ALLOWED") }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        guard let window = Reads.front() else { return say("ways \(label) \(app): no window") }
        let title = window.title ?? ""
        say("ways \(label): front \(app) window \(title.prefix(60))")
        try Proof.cost(label, "today") { try AccessibilityReader().snapshot()?.text }
        var left = 3_000
        if let text = Reads.find("AXTextArea", in: window, left: &left) {
            try Proof.cost(label, "text_visible") { Rush.visible(text) }
            try Proof.cost(label, "text_backward") { Rush.backward(text) }
        }
        left = 3_000
        if let table = Reads.find("AXTable", in: window, left: &left) {
            let rows = table.nodes(kAXVisibleRowsAttribute).count
            say("ways \(label): table visible rows \(rows)")
        }
        left = 3_000
        guard let area = Reads.find("AXWebArea", in: window, left: &left) else { return }
        try Proof.cost(label, "web_search") { visibleOnly(area)?.0 }
        say("ways \(label): web_search elements \(visibleOnly(area)?.1 ?? -1)")
        guard let screen = window.frame else { return }
        var questions = 0
        try Proof.cost(label, "web_frames") {
            var lines: [String] = []
            questions = 0
            framed(area, screen, &lines, &questions, depth: 0)
            return lines.joined(separator: "\n")
        }
        say("ways \(label): web_frames questions \(questions)")
    }

    static func pressEnd() {
        guard CGPreflightPostEventAccess() else { return say("keys NOT ALLOWED") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}

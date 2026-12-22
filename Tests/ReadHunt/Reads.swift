import AppKit
import ApplicationServices
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

final class Counts {
    var nodes = 0
    var nodeMilliseconds = 0.0
    var texts: [String: (reads: Int, characters: Int, milliseconds: Double)] = [:]

    func text(_ role: String, _ read: () -> String?) -> String? {
        let start = ContinuousClock.now
        let found = read()
        let spent = (ContinuousClock.now - start) / .milliseconds(1)
        let old = texts[role] ?? (0, 0, 0)
        texts[role] = (old.reads + 1, old.characters + (found?.utf16.count ?? 0), old.milliseconds + spent)
        return found
    }

    var line: String {
        let parts = texts.sorted { $0.value.milliseconds > $1.value.milliseconds }.map { item in
            "\(item.key):reads=\(item.value.reads),chars=\(item.value.characters),ms=\(f(item.value.milliseconds, 1))"
        }
        return "nodes \(nodes) node_ms \(f(nodeMilliseconds, 1)) \(parts.joined(separator: " "))"
    }
}

struct CountedNode: AccessibilityNode {
    let node: AXElementNode
    let counts: Counts

    var role: String? { counts.text("role") { node.role } }
    var subrole: String? { counts.text("subrole") { node.subrole } }
    var value: String? { counts.text("value") { node.value } }
    var title: String? { counts.text("title") { node.title } }
    var label: String? { counts.text("label") { node.label } }
    var url: String? { counts.text("url") { node.url } }
    var document: String? { counts.text("document") { node.document } }
    var placeholder: String? { counts.text("placeholder") { node.placeholder } }
    var urlRead: AttributeRead { node.urlRead }
    var documentRead: AttributeRead { node.documentRead }
    var childrenRead: [CountedNode]? { wrap(node.childrenRead) }

    func wrap(_ nodes: [AXElementNode]?) -> [CountedNode]? {
        nodes.map { list in list.map { CountedNode(node: $0, counts: counts) } }
    }

    func readInterfaceField() -> (label: String?, value: String?) { node.readInterfaceField() }

    func readWebArea() -> (url: AttributeRead, children: [CountedNode]?) {
        let area = node.readWebArea()
        return (area.url, wrap(area.children))
    }

    func readNode() -> (role: String?, isSecure: Bool, children: [CountedNode]?) {
        let start = ContinuousClock.now
        let read = node.readNode()
        counts.nodes += 1
        counts.nodeMilliseconds += (ContinuousClock.now - start) / .milliseconds(1)
        return (read.role, read.isSecure, wrap(read.children))
    }
}

enum Reads {
    static func keepAwakeInput(_ step: Int) {
        guard CGPreflightPostEventAccess() else { return }
        let event = CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved,
            mouseCursorPosition: CGPoint(x: 1_200 + step % 2, y: 780), mouseButton: .left
        )
        event?.post(tap: .cghidEventTap)
    }

    static func stutter(_ log: String, from: Double, to: Double) -> String {
        guard let text = try? String(contentsOfFile: log, encoding: .utf8) else { return "unknown" }
        var late = 0.0
        var each: [Double] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ").compactMap { Double($0) }
            guard parts.count == 3, parts[0] > from, parts[0] <= to else { continue }
            late += parts[1]
            each.append(parts[2])
        }
        return "\(f(late * 60 / (to - from), 0)) longest_each_second_ms \(spread(each, 0))"
    }

    static func front() -> AXElementNode? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXElementNode.bounded(AXUIElementCreateApplication(app.processIdentifier))
        return element.node(kAXFocusedWindowAttribute)
    }

    static func anatomy(_ label: String) throws {
        for _ in 0..<3 {
            guard let window = front() else { return say("anatomy \(label): no window") }
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            let counts = Counts()
            let root = CountedNode(node: window, counts: counts)
            let start = ContinuousClock.now
            let isBrowser = BrowserURLReader.isBrowser(bundleID: app)
            var found = ""
            var early = false
            var address = ""
            if isBrowser {
                let page = BrowserURLReader().walk(in: root)
                address = " address_ms \(f((ContinuousClock.now - start) / .milliseconds(1))) address_nodes \(counts.nodes)"
                if let url = page.page.address {
                    let walk = TextWalker().browserText(from: root, address: url).walk
                    found = walk.text
                    early = walk.stoppedEarly
                }
            } else {
                let walk = TextWalker().walkText(from: root)
                found = walk.text
                early = walk.stoppedEarly
            }
            let spent = (ContinuousClock.now - start) / .milliseconds(1)
            let kept = "kept_chars \(found.count) stopped_early \(early)"
            say("anatomy \(label) \(app): total_ms \(f(spent)) \(kept)\(address) \(counts.line)")
        }
        try area(label)
    }

    static func find(_ role: String, in node: AXElementNode, left: inout Int) -> AXElementNode? {
        guard left > 0 else { return nil }
        left -= 1
        let read = node.readNode()
        if read.role == role { return node }
        for child in read.children ?? [] {
            if let found = find(role, in: child, left: &left) { return found }
        }
        return nil
    }

    static func range(_ node: AXElementNode, _ length: Int) -> String? {
        var range = CFRange(location: 0, length: length)
        guard let wanted = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            node.element, kAXStringForRangeParameterizedAttribute as CFString, wanted, &value
        )
        return result == .success ? value as? String : nil
    }

    static func size(_ node: AXElementNode) -> Int? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            node.element, kAXNumberOfCharactersAttribute as CFString, &value
        )
        return result == .success ? value as? Int : nil
    }

    static func area(_ label: String) throws {
        var left = 300
        guard let window = front(), let area = find("AXTextArea", in: window, left: &left) else { return }
        for way in ["whole", "first50k", "size"] {
            let before = try Machine.read()
            let own = Usage.of()
            let start = ContinuousClock.now
            var characters = 0
            for _ in 0..<40 {
                switch way {
                case "whole": characters = area.value?.utf16.count ?? -1
                case "first50k":
                    let whole = size(area) ?? 0
                    characters = range(area, min(whole, 50_100))?.utf16.count ?? -1
                default: characters = size(area) ?? -1
                }
            }
            let wall = (ContinuousClock.now - start) / .milliseconds(1) / 40
            let mine = (Usage.of().cpu - own.cpu) * 1_000 / 40
            let after = try Machine.read()
            var theirs = 0.0
            for (pid, entry) in after where Machine.isRead(entry.name) {
                theirs += entry.cpu - (before[pid]?.cpu ?? 0)
            }
            let costs = "wall_ms \(f(wall, 2)) self_ms \(f(mine, 2)) app_ms \(f(theirs * 1_000 / 40, 2))"
            say("area \(label) \(way): chars \(characters) \(costs)")
        }
    }

    static func run(_ level: String, _ label: String, seconds: Double, idle: Bool, log: String) async throws {
        guard AccessibilityReader.isTrusted else { return say("read \(level) \(label): NOT ALLOWED") }
        let folder = try scratch("read")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let config = RecallConfig(dataDirectory: folder, transcriptionTier: .light)
        let reader = AccessibilityReader(exclusions: config.exclusions)
        let check = AccessibilityFrontWindowCheck(exclusions: config.exclusions)
        var survey: CaptureSurvey?
        nonisolated(unsafe) var content: SCShareableContent?
        if level == "titles" {
            survey = CaptureSurvey(exclusions: config.exclusions)
            content = try await SCShareableContent.everything()
        }
        var source: ScreenTextSource?
        if level == "text" {
            nonisolated(unsafe) let pipeline = try CapturePipeline.live(
                config: config, store: database.moments, shortestUpdateGap: 30
            )
            let made = ScreenTextSource(
                pipeline: pipeline, interval: config.captureInterval,
                secondsSinceInput: { ScreenTextSource.secondsSinceLastInput() }
            )
            await made.apply(RecordingState())
            try await made.start()
            source = made
        }
        if idle { try await Task.sleep(for: .seconds(31)) } else { try await Task.sleep(for: .seconds(3)) }
        let machine = try Machine.read()
        let own = Usage.of()
        let from = Date().timeIntervalSince1970
        let begin = ContinuousClock.now
        var times: [Double] = []
        var seen: [String: Int] = [:]
        var characters = 0
        var tick = 0
        while (ContinuousClock.now - begin) / .seconds(1) < seconds {
            if !idle, tick % 3 == 0 { keepAwakeInput(tick) }
            let start = ContinuousClock.now
            switch level {
            case "read":
                let snapshot = try reader.snapshot()
                characters = snapshot?.text.count ?? -1
                seen[snapshot?.bundleID ?? "none", default: 0] += 1
            case "front":
                let own = ProcessInfo.processInfo.processIdentifier
                if let window = FrontWindowJudge.frontWindow(in: OnScreenWindow.all(), ownProcessID: own),
                    let app = AccessibilityFrontWindowCheck.app(processID: window.processID)
                {
                    let found = check.read(app, window: window)
                    seen[found == nil ? "unread" : app.bundleID, default: 0] += 1
                }
            case "titles":
                if let content, let survey {
                    _ = survey.plan(of: content)
                    seen["windows", default: 0] += content.windows.count
                }
            default: break
            }
            times.append((ContinuousClock.now - start) / .milliseconds(1))
            tick += 1
            try await Task.sleep(until: begin + .seconds(tick * 2), clock: .continuous)
        }
        let wall = (ContinuousClock.now - begin) / .seconds(1)
        let used = Usage.of()
        let moved = Machine.moved(machine, try Machine.read(), wall: wall)
        let late = stutter(log, from: from, to: Date().timeIntervalSince1970)
        var parts = ["read \(level) \(label): self_pct \(f((used.cpu - own.cpu) / wall * 100, 3))"]
        parts.append("late_ms_min \(late)")
        parts.append("each_ms \(spread(times, 1)) chars \(characters)")
        parts.append("peak_MB \(f(used.lifetimePeak))")
        if let source {
            parts.append("moments \(try database.moments.count())")
            await source.stop()
        }
        let who = seen.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        parts.append("seen \(who.joined(separator: ",")) \(moved)")
        say(parts.joined(separator: " "))
    }
}

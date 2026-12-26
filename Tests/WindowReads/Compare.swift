import CryptoKit
import Foundation
import RecallCore

@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

final class Asked {
    var hash = SHA256()
    var count = 0
    func note(_ name: String, _ id: Int) {
        count += 1
        hash.update(data: Data("\(name)\(id);".utf8))
    }
}

final class Spot {
    let id: Int
    var role: String
    var text: String?
    var laterText: String?
    var children: [Spot]
    var laterChildren: [Spot]?
    var address: String?
    var secure = false
    var reads = 0

    init(_ id: Int, _ role: String, _ text: String? = nil, _ children: [Spot] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.children = children
    }
}

struct SpotNode: AccessibilityNode {
    let spot: Spot
    let asked: Asked

    func ask<Value>(_ name: String, _ value: Value) -> Value {
        asked.note(name, spot.id)
        return value
    }

    var role: String? { ask("role", spot.role) }
    var subrole: String? { ask("subrole", spot.secure ? "AXSecureTextField" : nil) }
    var value: String? {
        spot.reads += 1
        let now = spot.reads > 1 ? spot.laterText ?? spot.text : spot.text
        return ask("value", now.map { NSMutableString(string: $0) as String })
    }
    var title: String? { ask("title", spot.text) }
    var label: String? { ask("label", spot.text) }
    var url: String? { ask("url", spot.address) }
    var document: String? { ask("document", nil) }
    var placeholder: String? { ask("placeholder", nil) }
    var urlRead: AttributeRead { ask("urlRead", AttributeRead(spot.address)) }
    var documentRead: AttributeRead { ask("documentRead", .missing) }
    var childrenRead: [SpotNode]? {
        spot.reads += 1
        let now = spot.reads > 1 ? spot.laterChildren ?? spot.children : spot.children
        return ask("children", now.map { SpotNode(spot: $0, asked: asked) })
    }
}

enum Compare {
    static let kinds = [
        "form", "short-document", "long-document-typing", "long-document-end",
        "long-document-still",
        "terminal", "fast-terminal", "chat", "web", "changes-mid-read", "secrets",
        "unusual-characters",
        "code",
    ]

    static let secrets = [
        "pin: 4821", "my PIN is 4 8 2 9", "security code: 123",
        "card number is 4242 4242 4242 4242",
        "password: xQ7vTb2KmZ9r", "p\u{200B}in is 9921", "\u{17F}ecurity code: 771", "cvv=123",
        "Card\u{3000}Number\u{FF1A}4242", "opinion is 4242", "shopping: 1234",
        "API_KEY=ab12CD34ef56GH78ij90KL12",
        "https://example.test/?token=abcdef123456&x=1",
        "curl -u sam:hunter2go https://example.test",
    ]

    static func window(_ kind: String, _ step: Int, _ lines: inout [String], _ extra: inout Words)
        -> Spot
    {
        let area = { (text: String) in Spot(0, "AXWindow", nil, [Spot(1, "AXTextArea", text)]) }
        let rows = { (texts: [String], role: String) in
            texts.enumerated().map { Spot($0.offset + 10, role, $0.element) }
        }
        switch kind {
        case "form":
            lines[step % 10] += "x"
            return Spot(0, "AXWindow", nil, rows(lines, "AXStaticText"))
        case "short-document", "long-document-typing", "code":
            lines[2] = "word\(step) " + lines[2]
            return area(lines.joined(separator: "\n"))
        case "long-document-end":
            lines[2] += " word\(step)"
            return area(lines.joined(separator: "\n"))
        case "terminal", "fast-terminal":
            for _ in 0..<(kind == "terminal" ? 3 : 400) { lines.append(extra.sentence(9)) }
            return area(lines.joined(separator: "\n"))
        case "chat":
            if step % 4 == 0 { lines[1] += " more\(step)" }
            return Spot(0, "AXWindow", nil, [Spot(1, "AXTable", nil, rows(lines, "AXStaticText"))])
        case "web":
            lines[step % 40] += " word\(step)"
            let page = Spot(2, "AXWebArea", nil, rows(lines, "AXStaticText"))
            page.address = step < 30 ? "https://example.test/one" : "https://example.test/two"
            return Spot(0, "AXWindow", nil, [Spot(1, "AXToolbar", nil, []), page])
        case "changes-mid-read":
            let first = Spot(1, "AXGroup", nil, rows(lines, "AXStaticText"))
            let late = Spot(2, "AXTextField", "before \(step)")
            late.laterText = "after \(step) pin is 4821"
            let shown = Spot(3, "AXGroup", nil, rows(Array(lines.prefix(5)), "AXStaticText"))
            shown.laterChildren = rows(Array(lines.suffix(7)), "AXStaticText")
            if step % 3 == 0 { late.secure = true }
            return Spot(0, "AXWindow", nil, [first, late, shown, late, shown, first])
        case "secrets", "unusual-characters":
            lines[step % lines.count] = secrets[step % secrets.count] + " \(step)"
            return area(lines.joined(separator: "\n"))
        default:
            return area(lines.joined(separator: "\n"))
        }
    }

    static func start(_ kind: String) -> [String] {
        switch kind {
        case "form": return Parts.lines(12, 6)
        case "short-document", "changes-mid-read": return Parts.lines(60, 12)
        case "terminal": return Parts.lines(200, 9)
        case "fast-terminal": return Parts.lines(20, 9)
        case "web": return Parts.lines(900, 12)
        case "secrets": return Parts.lines(120, 9)
        case "unusual-characters":
            return Parts.lines(600, 9).enumerated().map {
                $0.offset % 7 == 0
                    ? $0.element + " caf\u{E9} \u{1F600} \u{200D} stra\u{DF}e" : $0.element
            }
        case "code": return Parts.code()
        default: return Parts.lines(3_000, 12)
        }
    }

    static func work(until end: Double) {
        var hash = SHA256()
        while threadCPU() < end { hash.update(data: filler) }
        withExtendedLifetime(hash.finalize()) {}
    }

    static let filler = Data(repeating: 7, count: 256)

    static func run(_ kind: String, extraWork: Double = 0) throws {
        let folder = try scratch("compare")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let feed = MadeFeed()
        let pipeline = CapturePipeline(
            provider: feed,
            store: database.moments,
            exclusions: .defaults,
            shortestUpdateGap: 30
        )
        let reader = AccessibilityReader(textReuse: IdleTextReuse(secondsSinceInput: { 0 }))
        let asked = Asked()
        var lines = start(kind)
        var extra = Words(state: 77)
        var each: [Double] = []
        var whole: [Double] = []
        var outcomes: [String: Int] = [:]
        for step in 0..<60 {
            let spot = window(kind, step, &lines, &extra)
            var empty = Parts.snapshot("", step)
            empty.isBrowser = kind == "web"
            if kind == "web" { empty.bundleID = "com.apple.Safari" }
            let node = SpotNode(spot: spot, asked: asked)
            let started = ContinuousClock.now
            let begin = threadCPU()
            feed.current = reader.readContent(in: node, snapshot: empty)
            let outcome = try pipeline.captureOnce()
            work(until: begin + (threadCPU() - begin) * (1 + extraWork))
            if step > 0 {
                each.append(threadCPU() - begin)
                whole.append((ContinuousClock.now - started) / .milliseconds(1))
            }
            outcomes[String(String(describing: outcome).prefix { $0 != "(" }), default: 0] += 1
        }
        try pipeline.finishHeld()
        var saved = SHA256()
        let moments = try database.moments.moments(from: .distantPast, to: .distantFuture)
        for moment in moments {
            let parts = [
                "\(moment.timestamp.timeIntervalSince1970)",
                "\(moment.updatedAt?.timeIntervalSince1970 ?? 0)",
                moment.bundleID, moment.windowTitle, moment.url ?? "none", moment.text,
            ]
            saved.update(data: Data(parts.joined(separator: "\u{1F}").utf8))
        }
        let short = { (digest: SHA256.Digest) in
            digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let names = outcomes.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(
            separator: ","
        )
        let middle = each.sorted()[each.count / 2]
        let clock = whole.sorted()[whole.count / 2]
        say(
            "compare \(kind) saved \(short(saved.finalize())) asked \(short(asked.hash.finalize())) "
                + "questions \(asked.count) moments \(moments.count) outcomes \(names) cpu_ms \(f(middle, 3)) clock_ms \(f(clock, 3))"
        )
    }
}

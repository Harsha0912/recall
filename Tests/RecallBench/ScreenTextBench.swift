import Foundation
import RecallCore
import RecallScreen

final class ReadCounter {
    var reads = 0
    var roles = 0
    var lists = 0

    func reset() {
        reads = 0
        roles = 0
        lists = 0
    }
}

struct FakeNode: AccessibilityNode {
    let counter: ReadCounter
    let storedRole: String
    let text: String?
    let kids: [FakeNode]
    var name: String?
    var address: String?

    var role: String? {
        counter.reads += 1
        counter.roles += 1
        return storedRole
    }
    var subrole: String? {
        counter.reads += 1
        return nil
    }
    var value: String? {
        counter.reads += 1
        return text
    }
    var title: String? {
        counter.reads += 1
        return text
    }
    var label: String? {
        counter.reads += 1
        return name ?? text
    }
    var url: String? {
        counter.reads += 1
        return address
    }
    var document: String? {
        counter.reads += 1
        return nil
    }
    var placeholder: String? {
        counter.reads += 1
        return nil
    }
    var children: [FakeNode] {
        counter.reads += 1
        counter.lists += 1
        return kids
    }
    var urlRead: AttributeRead {
        counter.reads += 1
        return address.map { AttributeRead.value($0) } ?? .missing
    }
    var documentRead: AttributeRead {
        counter.reads += 1
        return .missing
    }
    var childrenRead: [FakeNode]? {
        counter.reads += 1
        counter.lists += 1
        return kids
    }

    static func tree(nodes: Int, counter: ReadCounter) -> FakeNode {
        var random = SeededRandom(state: 11)
        var made = 0
        func build(depth: Int) -> FakeNode {
            made += 1
            let isText = random.next() % 10 < 4
            let role = isText ? "AXStaticText" : "AXGroup"
            let text =
                isText ? MadeUpText.sentence(&random, words: 2 + Int(random.next() % 8)) : nil
            var kids: [FakeNode] = []
            if depth < 18 {
                let fanOut = Int(random.next() % 5)
                for _ in 0..<fanOut where made < nodes {
                    kids.append(build(depth: depth + 1))
                }
            }
            return FakeNode(counter: counter, storedRole: role, text: text, kids: kids)
        }
        var rootKids: [FakeNode] = []
        while made < nodes {
            rootKids.append(build(depth: 1))
        }
        return FakeNode(counter: counter, storedRole: "AXWindow", text: nil, kids: rootKids)
    }

    static func browserWindow(pageNodes: Int, pageAddress: String?, counter: ReadCounter)
        -> FakeNode
    {
        func node(_ role: String, _ kids: [FakeNode] = []) -> FakeNode {
            FakeNode(counter: counter, storedRole: role, text: nil, kids: kids)
        }
        var bar = node("AXTextField")
        bar.name = "Address and search bar"
        let buttons = (0..<12).map { _ in node("AXButton") }
        let toolbar = node("AXToolbar", buttons + [bar])
        let tabs = node("AXTabGroup", (0..<20).map { _ in node("AXRadioButton") })
        var page = tree(nodes: pageNodes, counter: counter)
        page = FakeNode(counter: counter, storedRole: "AXWebArea", text: nil, kids: page.kids)
        page.address = pageAddress
        return node("AXWindow", [toolbar, tabs, node("AXGroup", [node("AXScrollArea", [page])])])
    }
}

enum ScreenTextBench {
    static func run(interval: Double) {
        print("== Screen text (one tick every \(interval) s)")
        for size in [500, 4_000] {
            let counter = ReadCounter()
            let root = FakeNode.tree(nodes: size, counter: counter)
            let walker = TextWalker()
            var text = ""
            counter.reset()
            text = walker.collectText(from: root)
            let readsPerWalk = counter.reads
            let roleReads = counter.roles
            report(
                measure("TextWalker, \(size) fake nodes, no IPC", calls: 50) {
                    text = walker.collectText(from: root)
                },
                every: interval
            )
            print(
                "  attribute reads per walk: \(readsPerWalk) (\(perElement(readsPerWalk, size + 1)) per element), role reads \(perElement(roleReads, size + 1)) per element, \(text.count) characters"
            )
        }

        browserWalk(interval: interval)

        let exclusions = ExclusionList.defaults
        let titles = (0..<20).map { "Pull request \($0) · Harsha0912/recall - Google Chrome" }
        report(
            measure("ExclusionList.isPrivateWindow, 20 window titles", calls: 200) {
                for title in titles {
                    _ = exclusions.isPrivateWindow(title: title)
                }
            },
            every: interval
        )

        for characters in [5_000, 50_000] {
            let snapshot = ScreenSnapshot(
                appName: "Editor",
                bundleID: "com.example.editor",
                windowTitle: "Made up window",
                text: MadeUpText.page(characters: characters),
                capturedAt: Date()
            )
            report(
                measure("ChangeDetector.fingerprint, \(characters) characters", calls: 200) {
                    _ = ChangeDetector.fingerprint(of: snapshot)
                },
                every: interval
            )
        }

        let redactor = Redactor()
        let fiftyThousand = MadeUpText.page(characters: 50_000)
        var perRule: [(String, Double)] = []
        for rule in RedactionRule.builtIn {
            let single = Redactor(rules: [rule])
            let result = measure(rule.name, calls: 5, warmup: 1) {
                _ = single.redact(fiftyThousand)
            }
            perRule.append((rule.name, result.cpuMilliseconds))
        }
        for (name, milliseconds) in perRule.sorted(by: { $0.1 > $1.1 }).prefix(6) {
            print(
                String(
                    format: "  rule %-40@ %7.2f ms cpu on 50,000 characters",
                    name as NSString,
                    milliseconds
                )
            )
        }
        for characters in [5_000, 50_000] {
            let page = MadeUpText.page(characters: characters)
            report(
                measure("Redactor.redact, \(characters) characters", calls: 20) {
                    _ = redactor.redact(page)
                },
                every: interval
            )
        }
    }

    static func browserWalk(interval: Double) {
        let cases: [(String, String?)] = [
            ("page with an address", "https://example.com/"),
            ("page with no address", nil),
        ]
        for (name, address) in cases {
            let counter = ReadCounter()
            let window = FakeNode.browserWindow(
                pageNodes: 4_000,
                pageAddress: address,
                counter: counter
            )
            let reader = BrowserURLReader()
            counter.reset()
            let walk = reader.walk(in: window)
            let (reads, roles, visited) = (counter.reads, counter.roles, max(counter.lists, 1))
            report(
                measure("BrowserURLReader.walk, \(name), no IPC", calls: 50) {
                    _ = reader.walk(in: window)
                },
                every: interval
            )
            print(
                "  elements visited: \(visited), attribute reads: \(reads) (\(perElement(reads, visited)) per element), role reads: \(roles) (\(perElement(roles, visited)) per element), found address: \(walk.page.address != nil)"
            )
        }
    }

    static func perElement(_ count: Int, _ elements: Int) -> String {
        String(format: "%.2f", Double(count) / Double(elements))
    }
}

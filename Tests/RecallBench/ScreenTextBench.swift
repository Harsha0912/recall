import Foundation
import RecallCore
import RecallScreen

final class ReadCounter {
    var reads = 0
}

struct FakeNode: AccessibilityNode {
    let counter: ReadCounter
    let storedRole: String
    let text: String?
    let kids: [FakeNode]

    var role: String? {
        counter.reads += 1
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
        return text
    }
    var url: String? {
        counter.reads += 1
        return nil
    }
    var document: String? {
        counter.reads += 1
        return nil
    }
    var children: [FakeNode] {
        counter.reads += 1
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
}

enum ScreenTextBench {
    static func run(interval: Double) {
        print("== Screen text (one tick every \(interval) s)")
        for size in [500, 4_000] {
            let counter = ReadCounter()
            let root = FakeNode.tree(nodes: size, counter: counter)
            let walker = TextWalker()
            var text = ""
            counter.reads = 0
            text = walker.collectText(from: root)
            let readsPerWalk = counter.reads
            report(
                measure("TextWalker, \(size) fake nodes, no IPC", calls: 50) {
                    text = walker.collectText(from: root)
                },
                every: interval
            )
            print(
                "  attribute reads per walk: \(readsPerWalk) (\(String(format: "%.2f", Double(readsPerWalk) / Double(size + 1))) per element), \(text.count) characters"
            )
        }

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
}

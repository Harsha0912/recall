import Foundation
import RecallCore

enum Rules {
    static func texts() -> [(String, String)] {
        let plain = Parts.lines(400, 12)
        var code: [String] = []
        var words = Words(state: 9)
        for index in 0..<900 {
            switch index % 6 {
            case 0: code.append("    let token\(index) = cache[\"key\(index)\"] ?? \"none\"")
            case 1: code.append("    guard user.password.count > \(index) else { return }")
            case 2: code.append("GET /items/\(index)?page=\(index % 90)&sort=name HTTP/1.1")
            case 3: code.append("2026-12-22 01:\(10 + index % 49):07 info pin \(index): " + words.sentence(3))
            case 4: code.append("    card.number = format(\(index * 7_919), style: .short)")
            default: code.append("    // " + words.sentence(6))
            }
        }
        let mixed = plain.enumerated().map { $0.offset % 5 == 0 ? "\u{201C}\($0.element)\u{201D} \u{2014} caf\u{E9} \u{1F600}" : $0.element }
        return [("plain", plain), ("code", code), ("mixed", mixed)].map { name, lines in
            (name, String(lines.joined(separator: "\n").prefix(50_000)))
        }
    }

    static func run() {
        for (name, text) in texts() {
            var costs: [(String, Double)] = []
            for rule in RedactionRule.builtIn {
                let one = Redactor(rules: [rule])
                _ = one.redact(text)
                var each: [Double] = []
                for _ in 0..<15 {
                    let start = threadCPU()
                    _ = one.redact(text)
                    each.append(threadCPU() - start)
                }
                costs.append((rule.name, each.sorted()[7]))
            }
            let all = Redactor()
            var whole: [Double] = []
            for _ in 0..<15 {
                let start = threadCPU()
                _ = all.redact(text)
                whole.append(threadCPU() - start)
            }
            say("rules \(name) chars \(text.count) all_ms \(f(whole.sorted()[7], 2))")
            for (rule, cost) in costs.sorted(by: { $0.1 > $1.1 }) { say("rule \(name) \(f(cost, 3)) \(rule)") }
        }
    }
}

import Foundation

struct Misspelling {
    struct Fix: Equatable {
        let word: String
        let cost: Double
    }

    private static let letters = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    private static let vowels = Set("aeiou".utf8)
    private static let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { Array($0.utf8) }
    private static let otherFirstLetter = 2.0

    static func fixes(for word: String) -> [Fix] {
        let typed = Array(word.utf8)
        var costs: [[UInt8]: Double] = [:]
        func offer(_ fixed: [UInt8], _ cost: Double) {
            guard fixed != typed, let first = fixed.first else { return }
            if typed.count <= 4, first != typed[0] { return }
            let total = 1.5 * cost + (first == typed[0] ? 0 : otherFirstLetter)
            costs[fixed] = min(costs[fixed] ?? .infinity, total)
        }
        for index in typed.indices {
            var fixed = typed
            if index + 1 < typed.count {
                fixed.swapAt(index, index + 1)
                offer(fixed, 0)
                fixed = typed
            }
            let extra = fixed.remove(at: index)
            let beside = [index - 1, index + 1].filter(typed.indices.contains).map { typed[$0] }
            offer(fixed, beside.contains(extra) ? 0 : beside.contains { near($0, extra) } ? 1 : 2)
        }
        for index in 0...typed.count {
            let beside = [index - 1, index].filter(typed.indices.contains).map { typed[$0] }
            for letter in letters {
                var fixed = typed
                fixed.insert(letter, at: index)
                offer(fixed, beside.contains(letter) ? 0 : 1)
            }
        }
        for index in typed.indices {
            for letter in letters where letter != typed[index] {
                var fixed = typed
                fixed[index] = letter
                let sounds = vowels.contains(letter) && vowels.contains(typed[index])
                offer(fixed, near(letter, typed[index]) ? 1 : sounds ? 1.5 : 2.5)
            }
        }
        return costs.map { Fix(word: String(decoding: $0.key, as: UTF8.self), cost: $0.value) }
            .sorted { ($0.cost, $0.word) < ($1.cost, $1.word) }
    }

    static func splits(of word: String) -> [String] {
        let shortest = 3
        guard word.count >= shortest * 2 else { return [] }
        return (shortest...(word.count - shortest)).map { size in
            word.prefix(size) + "-" + word.dropFirst(size)
        }
    }

    private static func near(_ first: UInt8, _ second: UInt8) -> Bool {
        guard let left = place(of: first), let right = place(of: second) else { return false }
        let across = right.column - left.column
        switch right.row - left.row {
        case 0: return abs(across) == 1
        case 1: return across == 0 || across == -1
        case -1: return across == 0 || across == 1
        default: return false
        }
    }

    private static func place(of letter: UInt8) -> (row: Int, column: Int)? {
        for (row, keys) in rows.enumerated() {
            if let column = keys.firstIndex(of: letter) { return (row, column) }
        }
        return nil
    }
}

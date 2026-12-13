enum MentionFilter {
    static let maximum: Int32 = 3

    static func sql(firstParameter first: Int32, table: String = "") -> String {
        let checks = (first..<first + maximum).map { number in
            "instr(lower(\(table)window_title), lower(?\(number))) > 0"
                + " OR instr(lower(coalesce(\(table)url, '')), lower(?\(number))) > 0"
        }
        return "(?\(first) IS NULL OR " + checks.joined(separator: " OR ") + ")"
    }

    static func bind(_ words: [String], to statement: Statement, from first: Int32) throws {
        for offset in 0..<Int(maximum) {
            let word = words.indices.contains(offset) ? words[offset] : nil
            try statement.bind(word, at: first + Int32(offset))
        }
    }
}

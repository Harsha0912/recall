public func crashCheck(_ history: RecallDatabase) throws -> String {
    try history.database.locked {
        var found: [String] = []
        for check in ["cipher_integrity_check", "integrity_check(3)"] {
            let statement = try history.database.prepare("PRAGMA \(check)")
            while try statement.step(), found.count < 4 {
                if let text = statement.string(at: 0), text != "ok" { found.append(text) }
            }
        }
        return found.isEmpty ? "SOUND" : "DAMAGED " + found.joined(separator: " | ")
    }
}

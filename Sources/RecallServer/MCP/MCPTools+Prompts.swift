import Foundation

extension MCPTools {
    static let prompts: [JSONValue] = [
        .object([
            "name": .string("standup"),
            "title": .string("Standup"),
            "description": .string(
                "Draft a standup update from Recall's recap of one day, yesterday by default."
            ),
            "arguments": .array([
                .object([
                    "name": .string("date"),
                    "description": .string("The day, like 2026-11-28. Defaults to yesterday."),
                    "required": .bool(false),
                ])
            ]),
        ])
    ]

    static let messageEvidence = """
        Open threads, drafts and seen times don't prove typing, authorship, active duration \
        or decisions. Distinguish received from sent. Require independent evidence of the \
        user's outgoing action in that thread at that time.
        """

    static let standupAsk =
        "Draft my standup update from this Recall recap. Use three short parts: what I did, "
        + "what I'm doing next, and anything blocking me. Say only what the recap supports, "
        + "and ask me for next steps and blockers if it doesn't show them. " + messageEvidence

    func standup(arguments: [String: JSONValue], now: Date) throws -> JSONValue {
        guard let queries else {
            throw APIError.badRequest(Self.nothingRecorded(in: dataFolder))
        }
        let given = try Self.strings(from: arguments)["date"]?
            .trimmingCharacters(in: .whitespaces)
        let date = given.flatMap { $0.isEmpty ? nil : $0 } ?? Self.yesterday(now: now)
        let digest = try queries.digest(QueryParameters(["date": date], now: now))
        let text = Self.standupAsk + "\n\n" + digest.markdown
        return .object([
            "description": .string("Standup for \(date)"),
            "messages": .array([
                .object([
                    "role": .string("user"),
                    "content": .object([
                        "type": .string("text"),
                        "text": .string(Self.visible(text)),
                    ]),
                ])
            ]),
        ])
    }

    static func yesterday(now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        return formatter.string(from: day)
    }
}

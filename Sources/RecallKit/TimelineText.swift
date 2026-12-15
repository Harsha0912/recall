public enum TimelineText {
    public static let limit = 2_000
    public static let headLength = 500
    public static let gap = "\n…\n"
    static let lineSlack = 200

    public static func clip(_ text: String) -> String {
        guard text.count > limit else { return text }
        let tailLength = limit - headLength - gap.count
        var head = text[..<text.index(text.startIndex, offsetBy: headLength)]
        if let newline = head.lastIndex(where: \.isNewline),
            head.distance(from: newline, to: head.endIndex) <= lineSlack
        {
            head = head[..<newline]
        }
        var tail = text[text.index(text.endIndex, offsetBy: -tailLength)...]
        if let newline = tail.firstIndex(where: \.isNewline),
            tail.distance(from: tail.startIndex, to: newline) < lineSlack
        {
            tail = tail[tail.index(after: newline)...]
        }
        return String(head) + gap + String(tail)
    }
}

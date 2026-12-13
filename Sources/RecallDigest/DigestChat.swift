public enum DigestChat {
    public struct Piece: Equatable, Sendable {
        public var text: String
        public var isTemplate: Bool

        public init(_ text: String, isTemplate: Bool) {
            self.text = text
            self.isTemplate = isTemplate
        }
    }

    public static let cutNote = "\n(The rest of the day was cut to fit the model.)"

    public static func pieces(system: String, user: String) -> [Piece] {
        [
            Piece("<|im_start|>system\n", isTemplate: true),
            Piece(system, isTemplate: false),
            Piece("<|im_end|>\n<|im_start|>user\n", isTemplate: true),
            Piece(user, isTemplate: false),
            Piece("<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", isTemplate: true),
        ]
    }

    public static func shortened(_ user: String, keeping fraction: Double) -> String {
        let keep = max(0, Int(Double(user.count) * min(1, max(0, fraction))))
        guard keep < user.count else { return user }
        var kept = String(user.prefix(keep))
        if let lastLine = kept.lastIndex(of: "\n") {
            kept = String(kept[..<lastLine])
        }
        return kept + cutNote
    }
}

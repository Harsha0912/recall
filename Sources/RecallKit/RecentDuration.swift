public enum RecentDuration {
    public static let maximumMinutes = 7 * 24 * 60

    public static func minutes(from text: String) -> Int? {
        guard let unit = text.last, let amount = Int(text.dropLast()), amount > 0 else {
            return nil
        }
        let minutes: Int
        switch unit {
        case "m": minutes = amount
        case "h":
            guard amount <= maximumMinutes / 60 else { return nil }
            minutes = amount * 60
        default: return nil
        }
        return minutes <= maximumMinutes ? minutes : nil
    }
}

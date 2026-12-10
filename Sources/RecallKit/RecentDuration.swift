/// Reads the `--last` value of `recall delete`: `5m`, `15m`, `60m`, or any
/// whole number of minutes (`m`) or hours (`h`), up to a week.
public enum RecentDuration {
    public static let maximumMinutes = 7 * 24 * 60

    /// Whole minutes, or nil when the text is not a valid duration.
    public static func minutes(from text: String) -> Int? {
        guard let unit = text.last, let amount = Int(text.dropLast()), amount > 0 else {
            return nil
        }
        let minutes: Int
        switch unit {
        case "m": minutes = amount
        case "h": minutes = amount * 60
        default: return nil
        }
        return minutes <= maximumMinutes ? minutes : nil
    }
}

import Foundation

public enum OwnApp {
    public static let bundleID = "io.github.harsha0912.recall"
    public static let name = "Recall"

    public static func isRecall(_ other: String) -> Bool {
        other.caseInsensitiveCompare(bundleID) == .orderedSame
    }
}

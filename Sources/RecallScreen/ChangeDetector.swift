import CryptoKit
import Foundation

/// Decides whether a snapshot is worth saving, by comparing it with the last
/// one we saved.
///
/// The screen is still most of the time. Skipping repeats keeps the database
/// small and the battery cool. Two snapshots count as the same when the app,
/// window title, URL and text match after whitespace is tidied up, so a
/// blinking cursor or reflowed line does not create a new moment.
public struct ChangeDetector: Sendable {
    /// The fingerprint of the last snapshot that was saved.
    public private(set) var lastFingerprint: String?

    public init(lastFingerprint: String? = nil) {
        self.lastFingerprint = lastFingerprint
    }

    /// True when `snapshot` differs from the last saved one.
    public func hasChanged(_ snapshot: ScreenSnapshot) -> Bool {
        Self.fingerprint(of: snapshot) != lastFingerprint
    }

    /// Call this after a snapshot is saved. We do not remember snapshots that
    /// were dropped, so the next good one still counts as new.
    public mutating func markSaved(_ snapshot: ScreenSnapshot) {
        lastFingerprint = Self.fingerprint(of: snapshot)
    }

    /// A SHA-256 hash of the parts that matter. A hash is short to keep in
    /// memory and stays the same across app restarts, unlike Swift's `Hasher`.
    public static func fingerprint(of snapshot: ScreenSnapshot) -> String {
        let parts = [
            snapshot.bundleID,
            snapshot.windowTitle,
            snapshot.url ?? "",
            normalize(snapshot.text),
        ]
        // The unit separator character cannot appear in normal text, so
        // ("ab", "c") and ("a", "bc") give different hashes.
        let joined = parts.joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Trims the ends and turns every run of spaces, tabs and newlines into one
    /// space.
    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

import CryptoKit
import Foundation

public struct ChangeDetector: Sendable {
    public private(set) var lastFingerprint: String?

    public init(lastFingerprint: String? = nil) {
        self.lastFingerprint = lastFingerprint
    }

    public func hasChanged(_ snapshot: ScreenSnapshot) -> Bool {
        Self.fingerprint(of: snapshot) != lastFingerprint
    }

    public mutating func markSaved(_ snapshot: ScreenSnapshot) {
        lastFingerprint = Self.fingerprint(of: snapshot)
    }

    public static func fingerprint(of snapshot: ScreenSnapshot) -> String {
        let parts = [
            snapshot.bundleID,
            snapshot.windowTitle,
            snapshot.url ?? "",
            normalize(snapshot.text),
        ]
        let joined = parts.joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

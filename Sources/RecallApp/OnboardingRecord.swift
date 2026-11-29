import Foundation
import RecallKit

/// What the user did with the onboarding window, saved as
/// `<data folder>/onboarding.json`.
///
/// It lives in the data folder, not in the app's UserDefaults, so a test run
/// with `RECALL_DATA_DIR` never changes what the real app remembers.
struct OnboardingRecord: Codable, Equatable {
    static let fileName = "onboarding.json"

    /// The permissions that were missing when the user finished or skipped.
    /// The window stays away while only these are missing.
    var skipped: [Permission]

    /// Whether the window should open at launch.
    ///
    /// It opens on the first launch (no record yet) and when a permission is
    /// missing that the user did not skip, for example one that was turned
    /// off in System Settings after onboarding.
    static func shouldShow(record: OnboardingRecord?, report: PermissionReport) -> Bool {
        guard let record else { return true }
        return report.missing.contains { !record.skipped.contains($0) }
    }

    static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    /// The saved record, or nil when there is none or it cannot be read. A
    /// broken file only means the window shows again.
    static func load(from dataDirectory: URL) -> OnboardingRecord? {
        guard let data = try? Data(contentsOf: url(in: dataDirectory)) else { return nil }
        return try? JSONDecoder().decode(OnboardingRecord.self, from: data)
    }

    /// Saves the record (0600), creating the data folder (0700) if needed.
    func save(in dataDirectory: URL) throws {
        try FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file = Self.url(in: dataDirectory)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

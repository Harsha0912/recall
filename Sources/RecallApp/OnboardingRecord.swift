import Foundation
import RecallKit

struct OnboardingRecord: Codable, Equatable {
    static let fileName = "onboarding.json"

    var skipped: [Permission]

    static func shouldShow(
        record: OnboardingRecord?,
        report: PermissionReport,
        permissions: [Permission] = Permission.requestable
    ) -> Bool {
        guard let record else { return true }
        return report.missing.contains { permissions.contains($0) && !record.skipped.contains($0) }
    }

    static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    static func load(from dataDirectory: URL) -> OnboardingRecord? {
        guard let data = try? Data(contentsOf: url(in: dataDirectory)) else { return nil }
        return try? JSONDecoder().decode(OnboardingRecord.self, from: data)
    }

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

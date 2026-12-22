import Foundation
import RecallKit

struct OnboardingRecord: Codable, Equatable {
    static let fileName = "onboarding.json"

    var skipped: [Permission]
    var isRelease: Bool?

    static func shouldShow(
        record: OnboardingRecord?,
        report: PermissionReport,
        permissions: [Permission] = Permission.requestable
    ) -> Bool {
        guard let record else { return true }
        return report.missing.contains { permissions.contains($0) && !record.skipped.contains($0) }
    }

    static func afterLaunch(_ record: Self?, moved: Bool, isRelease: Bool) -> Self? {
        guard let record, record.isRelease != true, !moved, isRelease else { return nil }
        return Self(skipped: record.skipped, isRelease: true)
    }

    static func afterClosing(
        missing: [Permission],
        moved: Bool,
        wasSkipped: [Permission],
        isRelease: Bool
    ) -> Self? {
        if moved, missing.contains(where: { !wasSkipped.contains($0) }) { return nil }
        return Self(skipped: missing, isRelease: isRelease ? true : nil)
    }

    static func checkCaptureStart(in dataDirectory: URL) throws {
        guard load(from: dataDirectory) == nil else { return }
        let control = RecordingControl(dataDirectory: dataDirectory)
        guard let state = try? control.read(), state.paused, state.pausedUntil == nil,
            !state.pauseIsUnknown, !state.pauseIsUnsaved
        else {
            throw InitialCaptureError.pauseNotConfirmed
        }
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

enum InitialCaptureError: Error, CustomStringConvertible {
    case pauseNotConfirmed

    var description: String {
        "Recall could not confirm the first pause. Finish setup or choose Pause Recording, then choose Retry. If that fails, check that the data folder is writable and reopen Recall."
    }
}

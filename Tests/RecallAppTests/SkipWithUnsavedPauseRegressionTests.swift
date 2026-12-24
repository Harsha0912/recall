import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallKit

@Test func skipSavesALaterPauseThatIsOnlyHeldInMemory() async throws {
    let folder = temporaryFolder("recall-skip-held-pause")
    let control = RecordingControl(dataDirectory: folder)
    func allowSaving(_ allowed: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: allowed ? 0o700 : 0o500],
            ofItemAtPath: folder.path
        )
    }
    func pausedOnDisk() throws -> Bool {
        let data = try Data(contentsOf: control.fileURL)
        return try JSONDecoder().decode(RecordingState.self, from: data).paused
    }
    defer {
        try? allowSaving(true)
        try? FileManager.default.removeItem(at: folder)
    }
    try control.write(RecordingState())
    let (states, sender) = AsyncStream.makeStream(of: RecordingState.self)
    let observation = control.observe(every: 3_600) { sender.yield($0) }
    defer { observation.cancel() }
    try allowSaving(false)
    #expect(throws: RecordingControlError.self) { try control.update { $0.paused = true } }
    for await state in states where state.pauseIsUnsaved { break }
    try allowSaving(true)
    try #require(control.holdsUnsavedPause)
    try #require(try !pausedOnDisk())

    try OnboardingChoice.skip(
        leaving: OnboardingRecord(skipped: []),
        firstPauseSaved: true,
        in: folder
    )

    #expect(try pausedOnDisk())
    #expect(!control.holdsUnsavedPause)
}

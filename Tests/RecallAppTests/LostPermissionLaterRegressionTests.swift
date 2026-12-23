import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

@MainActor
@Test func laterDoesNotSkipAPermissionLostInTheMove() throws {
    let folder = temporaryFolder("recall-lost-permission")
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = OnboardingRecord(skipped: [.microphone])
    try before.save(in: folder)
    let owner = OnboardingWindow(dataDirectory: folder)
    func moved(accessibility: PermissionState) -> OnboardingModel {
        owner.makeModel(
            returning: false,
            moved: true,
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: {
                PermissionReport(
                    accessibility: accessibility,
                    screenRecording: .granted,
                    microphone: .denied
                )
            }
        )
    }

    let lost = moved(accessibility: .denied)
    #expect(lost.stillWanted == [.accessibility])
    #expect(lost.skip(firstPauseSaved: true, in: folder, isRelease: true))
    #expect(OnboardingRecord.load(from: folder) == before)

    let settled = moved(accessibility: .granted)
    #expect(settled.stillWanted.isEmpty)
    #expect(settled.skip(firstPauseSaved: true, in: folder, isRelease: true))
    #expect(
        OnboardingRecord.load(from: folder)
            == OnboardingRecord(skipped: [.microphone], isRelease: true)
    )
}

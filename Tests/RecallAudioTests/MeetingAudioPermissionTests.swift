import Foundation
import Testing

@testable import RecallAudio

struct MeetingAudioPermissionTests {
    private let app = ListedApp(processID: 10, bundleID: "com.example.meeting")

    @Test func renewalExpiresWithoutAStopTask() {
        let clock = TestClock(Date())
        let permission = MeetingAudioPermission(now: { clock.instant })
        permission.useManual(false)
        permission.renew(app)
        let generation = permission.generation
        #expect(permission.allows(generation))
        clock.set(clock.wall(at: 3))
        #expect(!permission.allows(generation))
        #expect(permission.approvedApp == nil)
        permission.renew(app)
        #expect(!permission.allows(generation))
        #expect(permission.allows(permission.generation))
    }

    @Test func replacementAndRevocationInvalidateHeldWork() {
        let permission = MeetingAudioPermission()
        permission.useManual(false)
        permission.renew(app)
        let generation = permission.generation
        permission.renew(ListedApp(processID: 11, bundleID: app.bundleID))
        #expect(!permission.allows(generation))
        let replacement = permission.generation
        permission.end()
        #expect(!permission.allows(replacement))
    }

    @Test func repeatedRenewalPreservesCurrentWork() {
        let permission = MeetingAudioPermission()
        permission.useManual(false)
        permission.renew(app)
        let generation = permission.generation
        permission.renew(app)
        #expect(permission.generation == generation)
        #expect(permission.allows(generation))
    }

    @Test func manualCallModeIgnoresMeetingRevocation() {
        let permission = MeetingAudioPermission()
        let generation = permission.generation
        permission.renew(app)
        permission.end()
        #expect(permission.allows(generation))
        permission.useManual(false)
        #expect(!permission.allows(generation))
        #expect(!permission.allows(permission.generation))
    }

    @Test func staleSaveNeverExecutes() {
        let permission = MeetingAudioPermission()
        permission.useManual(false)
        permission.renew(app)
        let generation = permission.generation
        permission.end()
        var saved = false
        permission.withPermission(generation: generation, validating: { true }) { saved = true }
        #expect(!saved)
    }
}

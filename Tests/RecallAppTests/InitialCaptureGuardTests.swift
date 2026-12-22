import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

@Suite struct InitialCaptureGuardTests {
    @MainActor @Test func aMissingPauseOffersRetryWithoutBlamingTheDatabase() {
        var state = MenuState()
        state.openFailure = InitialCaptureError.pauseNotConfirmed.description
        state.initialPauseUnconfirmed = true
        #expect(state.menuStatus == "Recording Not Started")
        #expect(state.menuWarning?.action == .retry)
        state.openFailure = nil
        #expect(state.menuStatus != "Recording Not Started")
    }

    @Test func aMissingControlFileCannotEstablishTheInitialPause() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: InitialCaptureError.self) {
            try OnboardingRecord.checkCaptureStart(in: root)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func aPauseMustLastUntilSetupFinishes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let control = RecordingControl(dataDirectory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try control.write(RecordingState(paused: true))
        try OnboardingRecord.checkCaptureStart(in: root)
        try control.write(RecordingState(paused: true, pausedUntil: .distantFuture))
        #expect(throws: InitialCaptureError.self) {
            try OnboardingRecord.checkCaptureStart(in: root)
        }
        try control.write(RecordingState(paused: false))
        #expect(throws: InitialCaptureError.self) {
            try OnboardingRecord.checkCaptureStart(in: root)
        }
        try OnboardingRecord(skipped: []).save(in: root)
        try OnboardingRecord.checkCaptureStart(in: root)
        #expect(try !control.read().paused)
    }

    @Test func aPauseLostWhileTheLibraryOpensStopsStartup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let control = RecordingControl(dataDirectory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try control.write(RecordingState(paused: true))
        try OnboardingRecord.checkCaptureStart(in: root)
        try FileManager.default.removeItem(at: control.fileURL)
        #expect(try control.read().paused)
        #expect(throws: InitialCaptureError.self) {
            try OnboardingRecord.checkCaptureStart(in: root)
        }
        try Data("invalid".utf8).write(to: control.fileURL)
        #expect(throws: InitialCaptureError.self) {
            try OnboardingRecord.checkCaptureStart(in: root)
        }
        #expect(try Data(contentsOf: control.fileURL) == Data("invalid".utf8))
    }
}

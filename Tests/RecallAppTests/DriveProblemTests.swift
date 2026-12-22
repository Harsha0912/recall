import AppKit
import RecallDrive
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp

private struct Odd: Error {}

private let problems: [any Error] = [
    URLError(.notConnectedToInternet), URLError(.timedOut), URLError(.badServerResponse),
    SignInError.refused("access_denied"), SignInError.refused("server_error"),
    SignInError.stateMismatch, SignInError.noCode, SignInError.noRefreshToken,
    DriveError.signedOut, DriveError.http(status: 503), DriveError.http(status: 403),
    DriveError.incompleteListing, DriveError.invalidFileID, DriveError.notHTTP,
    StorageError.keychain(status: -25308), CocoaError(.fileWriteOutOfSpace), Odd(),
]

@Test func driveProblemsReadPlainlyAndKeepTheTechnicalTextApart() {
    for error in problems {
        for found in [
            DriveProblem(signingIn: error, isOn: false, isSignedIn: false),
            DriveProblem(turningOff: error, step: .starting, isOn: true),
        ] {
            #expect(found.details == "\(error)")
            for raw in ["Domain", "Code=", "Odd", "HTTP", "25308", "access_denied", "_error"] {
                #expect(!found.note.contains(raw), "\(found.note)")
            }
            #expect(found.note.hasSuffix("."))
        }
    }
    let offline = DriveProblem.advice(for: URLError(.notConnectedToInternet))
    #expect(offline.contains("internet connection"))
    #expect(DriveProblem.advice(for: CocoaError(.fileWriteOutOfSpace)).contains("storage space"))
}

@Test func aFailedSignInSaysWhatIsStillTrue() {
    let error = URLError(.timedOut)
    let first = DriveProblem(signingIn: error, isOn: false, isSignedIn: false).note
    #expect(first.contains("Google Drive is still off."))
    #expect(!first.contains("stay on this Mac"))
    let saved = DriveProblem(signingIn: error, isOn: false, isSignedIn: true).note
    #expect(saved.contains("still off"))
    #expect(saved.contains("Its Google sign-in is saved on this Mac."))
    let unread = DriveProblem(signingIn: error, isOn: false, isSignedIn: nil).note
    #expect(unread.contains("still off") && unread.contains("couldn’t check whether"))
    let again = DriveProblem(signingIn: error, isOn: true, isSignedIn: false).note
    #expect(again.contains("Old recordings stay on this Mac until you sign in."))
    #expect(!again.contains("still off"))
    let kept = DriveProblem(signingIn: error, isOn: true, isSignedIn: true).note
    #expect(!kept.contains("still off") && !kept.contains("until you sign in"))
}

@Test func aFailedTurnOffNeverSoundsSaferThanItIs() {
    let error = URLError(.timedOut)
    let early = DriveProblem(turningOff: error, step: .starting, isOn: true).note
    #expect(early.contains("it’s still on") && !early.contains("deleted"))
    let halfway = DriveProblem(turningOff: error, step: .deletingCopies, isOn: true).note
    #expect(halfway.contains("it’s still on"))
    #expect(halfway.contains("Some or all copies on Drive may already be deleted."))
    let unknown = DriveProblem(turningOff: error, step: .starting, isOn: false).note
    #expect(!unknown.contains("still on") && !unknown.contains("is off"))
    let last = DriveProblem(
        turningOff: StorageError.keychain(status: -25308),
        step: .signingOut,
        isOn: false
    ).note
    #expect(last.hasPrefix("Google Drive is off, but"))
    #expect(last.contains("couldn’t remove its Google sign-in"))
    #expect(last.hasSuffix("Choose Remove Google Sign-In under Storage to try again."))
    #expect(!last.contains("turn Google Drive on"))
    let expired = DriveProblem(turningOff: DriveError.signedOut, step: .starting, isOn: true)
    #expect(expired.note.hasSuffix("Sign in to Google Drive again, then turn it off."))
    #expect(expired.asksToSignIn)
    #expect(!DriveProblem(turningOff: error, step: .starting, isOn: true).asksToSignIn)
}

@Test func theSignInButtonsFollowWhatIsReallySaved() {
    let asks = GoogleDriveStatus.current(isOn: true, isSignedIn: true, asksToSignIn: true)
    #expect(asks.needsSignIn && !asks.hasLeftoverSignIn)
    let expired = GoogleDriveStatus.current(isOn: true, isSignedIn: false)
    #expect(expired.needsSignIn && expired.note == GoogleDriveStatus.signInAgain)
    let fine = GoogleDriveStatus.current(isOn: true, isSignedIn: true)
    #expect(!fine.needsSignIn && !fine.hasLeftoverSignIn && fine.note == nil)
    let left = GoogleDriveStatus.current(isOn: false, isSignedIn: true, asksToSignIn: true)
    #expect(!left.needsSignIn && left.hasLeftoverSignIn)
    #expect(left.note == GoogleDriveStatus.leftoverSignIn)
    let off = GoogleDriveStatus.current(isOn: false, isSignedIn: false)
    #expect(!off.needsSignIn && !off.hasLeftoverSignIn && off.note == nil)
    let failed = GoogleDriveStatus.current(isOn: false, isSignedIn: true, note: "Plain words.")
    #expect(failed.hasLeftoverSignIn && failed.note == "Plain words.")
}

@Test func anUnreadableKeychainNeverHidesTheWayToRemoveTheSignIn() {
    let unread = GoogleDriveStatus.current(isOn: false, isSignedIn: nil)
    #expect(unread.hasLeftoverSignIn && unread.note == GoogleDriveStatus.unreadSignIn)
    let on = GoogleDriveStatus.current(isOn: true, isSignedIn: nil)
    #expect(on.needsSignIn && !on.hasLeftoverSignIn)
    let problem = DriveProblem(removingSignIn: StorageError.keychain(status: -25308))
    #expect(problem.removalFailed)
    for isSignedIn in [true, false, nil] {
        let failed = GoogleDriveStatus.current(
            isOn: false,
            isSignedIn: isSignedIn,
            removalFailed: problem.removalFailed,
            note: problem.note
        )
        #expect(failed.hasLeftoverSignIn && failed.note == problem.note)
    }
}

@Test func askingToSignInAgainLastsUntilDriveIsOff() {
    let asks = GoogleDriveStatus.current(isOn: true, isSignedIn: true, asksToSignIn: true)
    #expect(asks.asksToSignIn && asks.note == GoogleDriveStatus.signInRejected)
    #expect(!GoogleDriveStatus.signInRejected.contains("stay on this Mac"))
    let later = GoogleDriveStatus.current(
        isOn: true,
        isSignedIn: true,
        asksToSignIn: asks.asksToSignIn,
        note: "Something else."
    )
    #expect(later.needsSignIn && later.asksToSignIn)
    #expect(
        !GoogleDriveStatus.current(isOn: false, isSignedIn: true, asksToSignIn: true).asksToSignIn
    )
}

@Test func copiedDetailsLeaveOutTheNamesOfDeletedRecordings() {
    let details = DriveProblem.details(forFailedCopies: [
        "2026/one.mov: http(status: 500)", "2026/two.mov: http(status: 500)",
    ])
    #expect(details == "Copies not deleted: 2\nhttp(status: 500)")
}

@Test func aLeftoverSignInCanBeRemovedAndFound() {
    for isSignedIn in [true, false, nil] {
        var state = MenuState()
        state.googleDrive = .current(isOn: false, isSignedIn: isSignedIn)
        let rows = SettingsSection.storage.groups(SettingsSection.storage.entries(for: state))
            .flatMap(\.rows)
        let found = rows.filter { $0.action == .removeGoogleSignIn }
        #expect(found.count == (isSignedIn == false ? 0 : 1))
        #expect(found.allSatisfy { SettingsItem(row: $0) == .driveSignOut })
    }
    let title = SettingsItem.driveSignOut.title
    #expect(SettingsItem.matching(title, in: SettingsItem.all).first == .driveSignOut)
}

@MainActor @Test(arguments: [13.0, 17, 20])
func theWayBackToSearchFitsInTheSidebar(size: Double) {
    let button = SettingsBackButton(place: "Search", title: "Back to Search") {}
        .font(.system(size: size))
    let width = NSHostingView(rootView: button).fittingSize.width
    #expect(width > 100 && width <= PanelMetrics.sidebar - PanelMetrics.tight, "\(width)")
}

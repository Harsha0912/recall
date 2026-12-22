import AppKit
import RecallDrive
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallKit

private struct Odd: Error {}

private let problems: [any Error] = [
    URLError(.notConnectedToInternet), URLError(.timedOut), URLError(.badServerResponse),
    SignInError.refused("access_denied"), SignInError.refused("server_error"),
    SignInError.stateMismatch, SignInError.noCode, SignInError.noRefreshToken,
    DriveError.signedOut, DriveError.accountChanged, DriveError.http(status: 503),
    DriveError.http(status: 403), DriveError.incompleteListing, DriveError.invalidFileID,
    DriveError.notHTTP, StorageError.keychain(status: -25308), CocoaError(.fileWriteOutOfSpace),
    Odd(),
]

@Test func driveProblemsReadPlainlyAndKeepTheTechnicalTextApart() {
    for error in problems {
        for found in [
            DriveProblem(signingIn: error),
            DriveProblem(turningOff: error, step: .starting, isOn: true),
            DriveProblem(turningOff: error, step: .signingOut, isOn: false),
        ] {
            #expect(found.details == "\(error)")
            for raw in ["Domain", "Code=", "Odd", "HTTP", "25308", "access_denied", "_error"] {
                #expect(!found.note.contains(raw), "\(found.note)")
            }
            #expect(found.note.hasSuffix("."))
        }
    }
    let offline = DriveProblem(signingIn: URLError(.notConnectedToInternet)).note
    #expect(offline.hasPrefix("Recall couldn’t finish signing in to Google Drive."))
    #expect(offline.contains("internet connection"))
    #expect(DriveProblem.advice(for: CocoaError(.fileWriteOutOfSpace)).contains("storage space"))
}

@Test func aFailedTurnOffNeverSoundsSaferThanItIs() {
    let error = URLError(.timedOut)
    let early = DriveProblem(turningOff: error, step: .starting, isOn: true).note
    #expect(early.contains("it’s still on") && !early.contains("deleted"))
    let halfway = DriveProblem(turningOff: error, step: .deletingCopies, isOn: true).note
    #expect(halfway.contains("it’s still on"))
    #expect(halfway.contains("Some or all copies on Google Drive may already be deleted."))
    let unknown = DriveProblem(turningOff: error, step: .deletingCopies, isOn: false).note
    #expect(!unknown.contains("still on") && !unknown.contains("is off"))
    let expired = DriveProblem(turningOff: DriveError.signedOut, step: .starting, isOn: true)
    #expect(expired.note.hasSuffix("Sign in to Google Drive again, then turn it off."))
    #expect(expired.asksToSignIn)
    #expect(!DriveProblem(turningOff: error, step: .starting, isOn: true).asksToSignIn)
}

@Test func aMissingSettingsFileIsNotDescribedAsOneThatIsThere() {
    let gone = ConfigFileError(
        path: "/made/up/config.json",
        reason: "It is missing.",
        isMissing: true
    )
    for step in [DriveProblem.TurnOffStep.starting, .deletingCopies] {
        let note = DriveProblem(turningOff: gone, step: step, isOn: true).note
        #expect(note.contains("config.json is missing") && note.contains("Put the file back"))
        #expect(!note.contains("Don’t delete it") && !note.contains("/made/up"))
    }
}

@Test func aSignInThatStaysIsNamedAndTriedAgainOnlyWhenThatIsTrue() {
    let error = StorageError.keychain(status: -25308)
    for signsOutLater in [true, false] {
        let problem = DriveProblem(
            turningOff: error,
            step: .signingOut,
            isOn: false,
            signsOutLater: signsOutLater
        )
        #expect(problem.note.contains("is off, but Recall couldn’t remove its Google sign-in"))
        #expect(problem.note.contains("Recall tries again") == signsOutLater)
        #expect(problem.note.contains("may still be in this Mac’s Keychain") != signsOutLater)
        #expect(!problem.asksToSignIn)
    }
}

@Test func theSignInButtonShowsWhileTheOldArchiveNeedsIt() {
    let expired = GoogleDriveStatus.current(isOn: true, isSignedIn: false)
    #expect(expired.needsSignIn && expired.note == GoogleDriveStatus.signInAgain)
    let fine = GoogleDriveStatus.current(isOn: true, isSignedIn: true)
    #expect(!fine.needsSignIn && fine.note == nil)
    for isSignedIn in [true, false] {
        let off = GoogleDriveStatus.current(isOn: false, isSignedIn: isSignedIn, asksToSignIn: true)
        #expect(!off.needsSignIn && !off.asksToSignIn && off.note == nil)
        let unable = GoogleDriveStatus.current(
            isOn: true,
            canReachDrive: false,
            isSignedIn: isSignedIn,
            asksToSignIn: true
        )
        #expect(!unable.needsSignIn && !unable.asksToSignIn)
        #expect(unable.note == GoogleDriveStatus.cannotReachDrive)
    }
}

@Test func aSignInGoogleRefusedKeepsItsButtonNextToAnotherNote() {
    let asks = GoogleDriveStatus.current(isOn: true, isSignedIn: true, asksToSignIn: true)
    #expect(asks.needsSignIn && asks.note == GoogleDriveStatus.signInAgain)
    let later = GoogleDriveStatus.current(
        isOn: true,
        isSignedIn: true,
        asksToSignIn: asks.asksToSignIn,
        note: "Something else."
    )
    #expect(later.needsSignIn && later.asksToSignIn && later.note == "Something else.")
}

@MainActor @Test(arguments: [13.0, 17, 20])
func theWayBackToSearchFitsInTheSidebar(size: Double) {
    let back = SettingsBackButton.toSearch {}
    #expect(back.title == "Back to Search")
    let button = back.font(.system(size: size))
    let width = NSHostingView(rootView: button).fittingSize.width
    #expect(width > 100 && width <= PanelMetrics.sidebar - PanelMetrics.tight, "\(width)")
}

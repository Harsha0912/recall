import Foundation
import RecallDrive
import RecallKit
import RecallStorage

struct DriveProblem: Equatable {
    let note: String
    let details: String
    var asksToSignIn = false
    var removalFailed = false

    init(signingIn error: any Error, isOn: Bool, isSignedIn: Bool?) {
        var note = "Recall couldn’t finish signing in to Google Drive."
        if !isOn, isSignedIn == true {
            note =
                "Recall couldn’t turn on Google Drive, so it’s still off. "
                + "Its Google sign-in is saved on this Mac."
        } else if !isOn {
            note += " Google Drive is still off."
            if isSignedIn == nil {
                note += " Recall couldn’t check whether a Google sign-in is saved on this Mac."
            }
        } else if isSignedIn != true {
            note += " Old recordings stay on this Mac until you sign in."
        }
        self.note = note + " " + Self.advice(for: error)
        details = "\(error)"
    }

    init(turningOff error: any Error, step: TurnOffStep, isOn: Bool) {
        details = "\(error)"
        guard step != .signingOut else {
            removalFailed = true
            self.note =
                "Google Drive is off, but Recall couldn’t remove its Google sign-in from this Mac. "
                + "Choose Remove Google Sign-In under Storage to try again."
            return
        }
        var note =
            isOn
            ? "Recall couldn’t turn off Google Drive, so it’s still on."
            : "Recall couldn’t finish turning off Google Drive."
        if step == .deletingCopies {
            note += " Some or all copies on Drive may already be deleted."
        }
        if case DriveError.signedOut = error {
            note += " Sign in to Google Drive again, then turn it off."
            asksToSignIn = true
        } else {
            note += " " + Self.advice(for: error)
        }
        self.note = note
    }

    init(removingSignIn error: any Error) {
        self.init(turningOff: error, step: .signingOut, isOn: false)
    }

    static func details(forFailedCopies errors: [String]) -> String {
        let reasons = Set(
            errors.map { error in
                error.range(of: ": ").map { String(error[$0.upperBound...]) } ?? error
            }
        )
        return (["Copies not deleted: \(errors.count)"] + reasons.sorted()).joined(separator: "\n")
    }

    enum TurnOffStep: Equatable {
        case starting, deletingCopies, signingOut
    }

    static func advice(for error: any Error) -> String {
        switch error {
        case SignInError.refused("access_denied"):
            "Google says access wasn’t allowed. Sign in again and allow it when Google asks."
        case SignInError.stateMismatch:
            "The answer didn’t belong to this sign-in. Try again, using only the page Recall opens."
        case SignInError.refused, DriveError.signedOut:
            "Google didn’t accept the sign-in. Sign in again."
        case SignInError.noRefreshToken:
            "Google didn’t let Recall stay signed in. Sign in again."
        case DriveError.http(let status) where status == 429 || status >= 500:
            "Google Drive has a problem right now. Try again later."
        case DriveError.http:
            "Google Drive didn’t accept the request. Try again later."
        case DriveError.incompleteListing:
            "Google Drive didn’t send its whole list of files. Try again later."
        case StorageError.keychain, StorageError.keyNotSaved:
            "Recall couldn’t use its Google sign-in in this Mac’s Keychain. Try again, and unlock the Keychain if macOS asks."
        case let error as URLError where offline.contains(error.code):
            "Recall couldn’t reach Google. Check your internet connection, then try again."
        default: ProblemAlert.advice(for: error)
        }
    }

    private static let offline: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed,
    ]
}

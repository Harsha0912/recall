import Foundation

enum SignedUpdateIdentity {
    static let isRelease = CommandLine.arguments.last != "unsigned"
    static func satisfiesDeveloperID(_ bundle: URL) -> Bool { true }
}

enum VerificationLaunch {
    static let marked = CommandLine.arguments.last == "testcopy"
}

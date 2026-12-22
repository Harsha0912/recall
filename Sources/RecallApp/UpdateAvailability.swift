import CoreFoundation
import Foundation
import RecallKit

enum UpdateAvailability: Equatable, Sendable {
    case ready(feed: URL)
    case unavailable(Reason)

    enum Reason: Equatable, Sendable {
        case notConfigured
        case unsafeConfiguration
        case verificationBuild
        case testRun
        case attendedChannel
        case notAnApp
        case translocated
        case failedToStart

        var explanation: String {
            switch self {
            case .notConfigured, .unsafeConfiguration:
                "This build of Recall does not include signed updates."
            case .verificationBuild:
                "Verification builds never update themselves."
            case .testRun:
                "Test runs never update themselves."
            case .attendedChannel:
                "This build gets updates from its own test channel."
            case .notAnApp:
                "Updates work only when Recall runs as Recall.app."
            case .translocated:
                "Move Recall to the Applications folder and open it again to get updates."
            case .failedToStart:
                "The updater could not start. Install the latest Recall by hand."
            }
        }

        var settingsExplanation: String {
            switch self {
            case .notConfigured, .unsafeConfiguration: "This copy can’t update itself."
            case .verificationBuild, .testRun, .attendedChannel, .notAnApp, .translocated,
                .failedToStart:
                explanation
            }
        }

        var nextStep: String? {
            switch self {
            case .notConfigured, .unsafeConfiguration:
                "When a signed release is published, follow the upgrade steps in its release notes. Signed copies update in one click."
            case .verificationBuild, .testRun, .attendedChannel, .notAnApp, .translocated,
                .failedToStart:
                nil
            }
        }
    }

    static let attendedKeys = [
        "RecallUpdateChannel", "RecallUpdateReviewKey", "RecallUpdateSequence",
    ]
    static let requiredSwitches = ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed"]
    static let forbiddenSwitches = [
        "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUEnableJavaScript",
    ]

    static func check(
        info: [String: Any],
        bundle: URL,
        environment: [String: String],
        verificationLaunch: Bool
    ) -> UpdateAvailability {
        if verificationLaunch || info["RecallVerificationOnly"] as? Bool == true {
            return .unavailable(.verificationBuild)
        }
        if environment[TestHooks.environmentKey] == "1" { return .unavailable(.testRun) }
        if attendedKeys.contains(where: { info[$0] != nil }) {
            return .unavailable(.attendedChannel)
        }
        guard bundle.pathExtension == "app" else { return .unavailable(.notAnApp) }
        if bundle.path.contains("/AppTranslocation/") { return .unavailable(.translocated) }
        if info["SUFeedURL"] == nil, info["SUPublicEDKey"] == nil {
            return .unavailable(.notConfigured)
        }
        guard let feed = secureFeed(info["SUFeedURL"]), isPublicKey(info["SUPublicEDKey"]),
            let expiry = info["SUSignedFeedFailureExpirationInterval"] as? NSNumber,
            CFGetTypeID(expiry) == CFNumberGetTypeID(), expiry == 0,
            requiredSwitches.allSatisfy({ info[$0] as? Bool == true }),
            forbiddenSwitches.allSatisfy({ name in
                guard let value = info[name] else { return name == "SUEnableJavaScript" }
                guard let flag = value as? NSNumber else { return false }
                return CFGetTypeID(flag) == CFBooleanGetTypeID() && !flag.boolValue
            })
        else { return .unavailable(.unsafeConfiguration) }
        return .ready(feed: feed)
    }

    private static func secureFeed(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text),
            url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
            url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }

    private static func isPublicKey(_ value: Any?) -> Bool {
        guard let text = value as? String, let key = Data(base64Encoded: text) else { return false }
        return key.count == 32 && key.base64EncodedString() == text && key.contains { $0 != 0 }
    }
}

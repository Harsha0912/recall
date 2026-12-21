import Foundation
import RecallKit

enum UpdateNowOrigin: Equatable, Sendable {
    case menu
    case command
}

enum UpdateNowStep: Equatable, Sendable {
    case checking
    case downloading(String)
    case waiting(String)
    case restarting(String)

    var line: String {
        switch self {
        case .checking: "Checking for updates…"
        case .downloading(let version): "Downloading Recall \(version)…"
        case .waiting(let version): "Recall \(version) is ready to install."
        case .restarting(let version):
            "Recall restarts in a few seconds to install \(version). Your other apps stay open."
        }
    }

    var version: String? {
        switch self {
        case .checking: nil
        case .downloading(let version), .waiting(let version), .restarting(let version): version
        }
    }

    var isStaged: Bool {
        switch self {
        case .waiting, .restarting: true
        case .checking, .downloading: false
        }
    }
}

enum UpdateNowResult: Equatable, Sendable {
    case upToDate
    case canceled(installsOnQuit: String?)
    case stopped(String)
    case needsAttention(String)
    case lowSpace(String, Int64)
    case busy
    case notSigned

    static let shownFor: TimeInterval = 10 * 60

    var line: String {
        switch self {
        case .upToDate: "Recall is up to date."
        case .canceled(nil): "Update canceled."
        case .canceled(let version?):
            "Update canceled. Recall \(version) installs when you quit Recall, or when you update again."
        case .stopped(let reason): "The update stopped. \(reason) Try again in a few minutes."
        case .needsAttention(let version):
            "Recall \(version) needs your review before it installs. Its details are open in the update window."
        case .lowSpace(let version, let bytes):
            "Recall needs about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) free to install \(version). Free up space, then try again."
        case .busy:
            "Recall is already checking for or downloading an update. Try again in a minute."
        case .notSigned:
            "This copy of Recall isn’t signed for one-click updates. When a signed release is published, follow the upgrade steps in its release notes."
        }
    }

    var version: String? {
        switch self {
        case .canceled(let version): version
        case .needsAttention(let version), .lowSpace(let version, _): version
        case .upToDate, .stopped, .busy, .notSigned: nil
        }
    }

    var phase: AppUpdateReport.Phase {
        switch self {
        case .upToDate: .upToDate
        case .canceled: .canceled
        case .needsAttention: .attention
        case .notSigned: .unavailable
        case .stopped, .lowSpace, .busy: .stopped
        }
    }
}

struct UpdateOffer: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case install
        case attend
        case lowSpace(Int64)
        case decline
    }

    static let margin: Int64 = 256 * 1024 * 1024

    var version: String
    var bytes: UInt64
    var downloaded: Bool
    var informationOnly: Bool
    var majorUpgrade: Bool

    var neededBytes: Int64 {
        guard !downloaded else { return Self.margin }
        return min(Int64(clamping: bytes), Int64.max / 4) * 3 + Self.margin
    }

    func decision(freeBytes: Int64?) -> Decision {
        if informationOnly || majorUpgrade { return .attend }
        guard let freeBytes, freeBytes < neededBytes else { return .install }
        return .lowSpace(neededBytes)
    }
}

import Foundation
import RecallKit
import RecallStorage

enum UpdateNowOrigin: Equatable, Sendable {
    case menu
    case command
}

struct UpdateLibraryProof: Equatable, Sendable {
    var schema: Int
    var history: Bool
}

enum UpdateNowStep: Equatable, Sendable {
    case checking
    case downloading(String)
    case waiting(String)
    case restarting(String)
    case handedOff(String)

    var line: String {
        switch self {
        case .checking: "Checking for updates…"
        case .downloading(let version): "Downloading Recall \(version)…"
        case .waiting(let version): "Recall \(version) is ready to install."
        case .restarting(let version):
            "Recall restarts in a few seconds to install \(version). Your other apps stay open."
        case .handedOff(let version):
            "Recall is restarting now to install \(version). It’s too late to cancel."
        }
    }

    var version: String? {
        switch self {
        case .checking: nil
        case .downloading(let version), .waiting(let version), .restarting(let version),
            .handedOff(let version):
            version
        }
    }

    var isStaged: Bool {
        switch self {
        case .waiting, .restarting, .handedOff: true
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
    case spaceUnknown(String)
    case notRestarted(String, canRetry: Bool)
    case libraryUnready
    case libraryFailed(installsOnQuit: String?)
    case busy
    case notSigned
    case returned(UpdateWayBack.Result)

    static let shownFor: TimeInterval = 10 * 60
    static let returnedShownFor: TimeInterval = 24 * 60 * 60

    var shownFor: TimeInterval {
        if case .returned = self { return Self.returnedShownFor }
        return Self.shownFor
    }

    var line: String {
        switch self {
        case .returned(let result): result.line
        case .upToDate: "Recall is up to date."
        case .canceled(nil): "Update canceled."
        case .canceled(let version?):
            "Update canceled. Recall \(version) is downloaded and may install when you quit Recall. To install it now, choose Update Now."
        case .stopped(let reason): "The update stopped. \(reason) Try again in a few minutes."
        case .needsAttention(let version):
            "Recall \(version) needs your review before it installs. Its details are open in the update window."
        case .lowSpace(let version, let bytes):
            "Recall needs about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) free to install \(version). Free up space, then try again."
        case .spaceUnknown(let version):
            "Recall couldn’t check the free space needed to install \(version), so it didn’t start the update. Try again in a few minutes."
        case .notRestarted(let version, canRetry: true):
            "Recall hasn’t restarted to install \(version) yet. It may still be saving. To try again, choose Update Now."
        case .notRestarted(let version, canRetry: false):
            "Recall hasn’t restarted to install \(version). It may install when you quit Recall."
        case .libraryUnready:
            "Recall couldn’t confirm that its library is open and readable, so it didn’t start the update. Try again when Recall has finished starting."
        case .libraryFailed(nil):
            "Recall can’t update while its library is unavailable, so it didn’t start the update. Follow Recall’s steps for the library first."
        case .libraryFailed(let version?):
            "Recall can’t update while its library is unavailable, so it didn’t install Recall \(version). Follow Recall’s steps for the library first. The downloaded update may install when Recall quits."
        case .busy:
            "Recall is already checking for or downloading an update. Try again in a minute."
        case .notSigned:
            "This copy of Recall can’t update in one click. When a new release is out, follow the steps in its release notes to update."
        }
    }

    var version: String? {
        switch self {
        case .canceled(let version), .libraryFailed(let version): version
        case .returned(let result): result.failed
        case .needsAttention(let version), .lowSpace(let version, _), .spaceUnknown(let version),
            .notRestarted(let version, _):
            version
        case .upToDate, .stopped, .libraryUnready, .busy, .notSigned: nil
        }
    }

    var phase: AppUpdateReport.Phase {
        switch self {
        case .upToDate: .upToDate
        case .canceled: .canceled
        case .needsAttention: .attention
        case .notSigned: .unavailable
        case .stopped, .lowSpace, .spaceUnknown, .notRestarted, .libraryUnready, .libraryFailed,
            .busy, .returned:
            .stopped
        }
    }
}

struct UpdateOffer: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case install
        case attend
        case lowSpace(Int64)
        case unknownSpace
        case decline
    }

    static let margin: Int64 = 256 * 1024 * 1024

    static func freeBytes(beside app: URL) -> Int64? {
        DatabaseUpgrade.availableBytes(in: app.deletingLastPathComponent())
    }

    var version: String
    var bytes: UInt64
    var downloaded: Bool
    var informationOnly: Bool
    var majorUpgrade: Bool
    var installing = false

    var neededBytes: Int64 {
        guard !downloaded else { return Self.margin }
        return min(Int64(clamping: bytes), Int64.max / 4) * 3 + Self.margin
    }

    func decision(freeBytes: Int64?) -> Decision {
        if informationOnly || majorUpgrade { return .attend }
        guard let freeBytes else { return .unknownSpace }
        return freeBytes < neededBytes ? .lowSpace(neededBytes) : .install
    }
}

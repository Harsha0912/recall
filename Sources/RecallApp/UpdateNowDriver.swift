import Foundation
import Sparkle

extension SPUStandardUserDriver: StandardUpdateWindows {}

extension UpdateChoice {
    var sparkle: SPUUserUpdateChoice {
        switch self {
        case .install: .install
        case .dismiss: .dismiss
        case .skip: .skip
        }
    }

    init(_ choice: SPUUserUpdateChoice) {
        switch choice {
        case .install: self = .install
        case .skip: self = .skip
        default: self = .dismiss
        }
    }
}

@MainActor
final class UpdateNowDriver: NSObject, SPUUserDriver {
    let standard: SPUStandardUserDriver
    let router: UpdateNowRouter

    init(standard: SPUStandardUserDriver) {
        self.standard = standard
        router = UpdateNowRouter(windows: standard)
        super.init()
    }

    static func offer(_ item: SUAppcastItem, stage: SPUUserUpdateStage) -> UpdateOffer {
        UpdateOffer(
            version: item.displayVersionString,
            bytes: item.contentLength,
            downloaded: stage != .notDownloaded,
            informationOnly: item.isInformationOnlyUpdate,
            majorUpgrade: item.isMajorUpgrade,
            installing: stage == .installing
        )
    }

    func begin(_ updater: SPUUpdater) -> Bool {
        router.begin(canCheck: updater.canCheckForUpdates && !updater.sessionInProgress) {
            updater.checkForUpdates()
        }
    }

    func cancel() {
        router.cancel()
    }

    func show(
        _ request: SPUUpdatePermissionRequest,
        reply: @escaping (SUUpdatePermissionResponse) -> Void
    ) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        guard router.checking(cancellation: cancellation) == .standard else { return }
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        let (route, relay) = router.found(
            Self.offer(appcastItem, stage: state.stage),
            userInitiated: state.userInitiated
        ) { reply($0.sparkle) }
        guard route == .standard else { return }
        standard.showUpdateFound(with: appcastItem, state: state) { relay.send(UpdateChoice($0)) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        guard router.progress() == .standard else { return }
        standard.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        guard router.progress() == .standard else { return }
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(
        _ error: any Error,
        acknowledgement: @escaping () -> Void
    ) {
        guard router.notFound(Self.noUpdate(error)) == .standard else {
            acknowledgement()
            return
        }
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard router.failed(error.localizedDescription) == .standard else {
            acknowledgement()
            return
        }
        standard.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        guard router.downloading(cancellation: cancellation) == .standard else { return }
        standard.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard router.progress() == .standard else { return }
        standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard router.progress() == .standard else { return }
        standard.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        guard router.extracting() == .standard else { return }
        standard.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard router.progress() == .standard else { return }
        standard.showExtractionReceivedProgress(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let (route, relay) = router.ready { reply($0.sparkle) }
        guard route == .standard else { return }
        standard.showReady(toInstallAndRelaunch: { relay.send(UpdateChoice($0)) })
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        guard
            router.installing(
                terminated: applicationTerminated,
                retry: retryTerminatingApplication
            ) == .standard
        else { return }
        standard.showInstallingUpdate(
            withApplicationTerminated: applicationTerminated,
            retryTerminatingApplication: retryTerminatingApplication
        )
    }

    func showUpdateInstalledAndRelaunched(
        _ relaunched: Bool,
        acknowledgement: @escaping () -> Void
    ) {
        guard router.installed() == .standard else {
            acknowledgement()
            return
        }
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() {
        guard router.focus() == .standard else { return }
        standard.showUpdateInFocus()
    }

    func dismissUpdateInstallation() {
        router.dismissed()
        standard.dismissUpdateInstallation()
    }

    static func noUpdate(_ error: any Error) -> UpdateNowResult {
        let reason = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
        switch reason.flatMap({ SPUNoUpdateFoundReason(rawValue: $0.int32Value) }) {
        case .systemIsTooOld?, .systemIsTooNew?, .hardwareDoesNotSupportARM64?:
            return .stopped(error.localizedDescription)
        default:
            return .upToDate
        }
    }
}

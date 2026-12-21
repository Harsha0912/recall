import Foundation
import Sparkle

@MainActor
final class UpdateChoiceRelay {
    private var reply: ((SPUUserUpdateChoice) -> Void)?

    init(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.reply = reply
    }

    var isWaiting: Bool { reply != nil }

    func send(_ choice: SPUUserUpdateChoice) {
        let reply = reply
        self.reply = nil
        reply?(choice)
    }
}

@MainActor
final class UpdateNowDriver: NSObject, SPUUserDriver {
    private enum Pending {
        case found(SUAppcastItem, SPUUserUpdateState, UpdateChoiceRelay)
        case ready(UpdateChoiceRelay)
    }

    let standard: SPUStandardUserDriver
    weak var owner: AppUpdater?
    private(set) var isExpress = false
    private var cancellation: (() -> Void)?
    private var pending: Pending?

    init(standard: SPUStandardUserDriver) {
        self.standard = standard
        super.init()
    }

    static func offer(_ item: SUAppcastItem, stage: SPUUserUpdateStage) -> UpdateOffer {
        UpdateOffer(
            version: item.displayVersionString,
            bytes: item.contentLength,
            downloaded: stage != .notDownloaded,
            informationOnly: item.isInformationOnlyUpdate,
            majorUpgrade: item.isMajorUpgrade
        )
    }

    func begin(_ updater: SPUUpdater) -> Bool {
        guard let owner, !isExpress else { return false }
        switch pending {
        case .found(let item, let state, let relay)?:
            guard relay.isWaiting else { return false }
            isExpress = true
            pending = nil
            switch owner.updateNowFound(Self.offer(item, stage: state.stage)) {
            case .install:
                standard.dismissUpdateInstallation()
                relay.send(.install)
            case .attend:
                end()
                pending = .found(item, state, relay)
                standard.showUpdateInFocus()
            case .lowSpace, .decline:
                end()
                pending = .found(item, state, relay)
            }
            return true
        case .ready(let relay)?:
            guard relay.isWaiting else { return false }
            isExpress = true
            pending = nil
            standard.dismissUpdateInstallation()
            relay.send(.install)
            return true
        case nil:
            guard updater.canCheckForUpdates, !updater.sessionInProgress else { return false }
            isExpress = true
            updater.checkForUpdates()
            return true
        }
    }

    func cancel() {
        guard isExpress else { return }
        let cancellation = cancellation
        end()
        cancellation?()
    }

    private func end() {
        isExpress = false
        cancellation = nil
    }

    private func ended(_ result: UpdateNowResult) {
        guard isExpress else { return }
        end()
        owner?.updateNowEnded(result)
    }

    func show(
        _ request: SPUUpdatePermissionRequest,
        reply: @escaping (SUUpdatePermissionResponse) -> Void
    ) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        guard isExpress else {
            standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
            return
        }
        self.cancellation = cancellation
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        let relay = UpdateChoiceRelay(reply)
        guard isExpress, state.userInitiated, let owner else {
            ended(.busy)
            pending = .found(appcastItem, state, relay)
            standard.showUpdateFound(with: appcastItem, state: state) { relay.send($0) }
            return
        }
        cancellation = nil
        switch owner.updateNowFound(Self.offer(appcastItem, stage: state.stage)) {
        case .install:
            relay.send(.install)
        case .attend:
            end()
            pending = .found(appcastItem, state, relay)
            standard.showUpdateFound(with: appcastItem, state: state) { relay.send($0) }
        case .lowSpace, .decline:
            end()
            relay.send(.dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        guard !isExpress else { return }
        standard.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        guard !isExpress else { return }
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(
        _ error: any Error,
        acknowledgement: @escaping () -> Void
    ) {
        guard isExpress else {
            standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
            return
        }
        ended(Self.noUpdate(error))
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard isExpress else {
            standard.showUpdaterError(error, acknowledgement: acknowledgement)
            return
        }
        ended(.stopped(error.localizedDescription))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        guard isExpress else {
            standard.showDownloadInitiated(cancellation: cancellation)
            return
        }
        self.cancellation = cancellation
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard !isExpress else { return }
        standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard !isExpress else { return }
        standard.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        guard !isExpress else {
            cancellation = nil
            return
        }
        standard.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard !isExpress else { return }
        standard.showExtractionReceivedProgress(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let relay = UpdateChoiceRelay(reply)
        guard isExpress else {
            pending = .ready(relay)
            standard.showReady(toInstallAndRelaunch: { relay.send($0) })
            return
        }
        cancellation = nil
        relay.send(.install)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        guard !isExpress else { return }
        standard.showInstallingUpdate(
            withApplicationTerminated: applicationTerminated,
            retryTerminatingApplication: retryTerminatingApplication
        )
    }

    func showUpdateInstalledAndRelaunched(
        _ relaunched: Bool,
        acknowledgement: @escaping () -> Void
    ) {
        guard !isExpress else {
            acknowledgement()
            return
        }
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() {
        guard !isExpress else { return }
        standard.showUpdateInFocus()
    }

    func dismissUpdateInstallation() {
        pending = nil
        ended(.stopped("The update ended before it finished."))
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

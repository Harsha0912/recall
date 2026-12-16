import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallKit

@MainActor
private final class Report {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var progress: [LocalUpdateMonitor.Progress] = []

    func monitor(_ result: StagedUpdatePreview.Status) -> LocalUpdateMonitor {
        LocalUpdateMonitor(
            inspect: {
                #expect(!Thread.isMainThread)
                return result
            },
            clock: { self.time }
        )
    }

    func receive(_ value: LocalUpdateMonitor.Progress) {
        progress.append(value)
    }
}

@MainActor
struct LocalUpdateMonitorTests {
    private let installed = String(repeating: "1234abcd", count: 5)
    private let candidate = String(repeating: "5678efab", count: 5)

    @Test func coalescesManualAndAutomaticChecksAndAllowsManualRefresh() async throws {
        let report = Report()
        let monitor = report.monitor(.empty)
        let scan = monitor.refresh(manual: false, publish: report.receive)
        let overlapping = monitor.refresh(manual: true, publish: report.receive)
        #expect(overlapping == nil)
        #expect(report.progress == [.checking])
        await scan?.value
        #expect(report.progress == [.checking, .finished(.empty)])
        report.time.addTimeInterval(59)
        let early = monitor.refresh(manual: false, publish: report.receive)
        #expect(early == nil)
        report.time.addTimeInterval(1)
        await monitor.refresh(manual: false, publish: report.receive)?.value
        #expect(report.progress.last == .finished(.empty))
        #expect(report.progress.count == 4)
        #expect(report.progress.suffix(2) == [.checking, .finished(.empty)])
        await monitor.refresh(manual: true, publish: report.receive)?.value
        #expect(report.progress.suffix(2) == [.checking, .finished(.empty)])
    }

    @Test func verifiedFilesExpireAndLateCompletionsAreNotTrusted() async {
        let report = Report()
        let result = StagedUpdatePreview.Status.verified(
            revision: candidate,
            checkedAt: report.time,
            expiresAt: report.time.addingTimeInterval(12)
        )
        let monitor = report.monitor(result)
        await monitor.refresh(manual: false, publish: report.receive)?.value
        #expect(report.progress.last == .finished(result))
        report.time.addTimeInterval(11)
        let early = monitor.refresh(manual: false, publish: report.receive)
        #expect(early == nil)
        report.time.addTimeInterval(1)
        await monitor.refresh(manual: false, publish: report.receive)?.value
        #expect(report.progress.last == .finished(.unavailable))
        let fresh = Report()
        let lateMonitor = fresh.monitor(result)
        let task = lateMonitor.refresh(manual: false, publish: fresh.receive)
        fresh.time.addTimeInterval(12)
        await task?.value
        #expect(fresh.progress == [.checking, .finished(.unavailable)])
    }

    @Test func clockRollbackRechecksAndBackwardsCompletionHidesPriorEvidence() async {
        let report = Report()
        let monitor = report.monitor(.empty)
        await monitor.refresh(manual: false, publish: report.receive)?.value
        report.time.addTimeInterval(-1)
        let recheck = monitor.refresh(manual: false, publish: report.receive)
        #expect(report.progress.last == .checking)
        report.time.addTimeInterval(-30)
        await recheck?.value
        #expect(report.progress.last == .finished(.unavailable))
    }

    @Test func reopeningGeneralRefreshesOnlyAnEnrolledBuild() {
        var actions: [MenuAction] = []
        let model = SettingsModel(
            login: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            usage: { nil },
            handle: { actions.append($0) }
        )
        model.refresh()
        #expect(actions.isEmpty)
        model.state.localUpdate = .finished(.empty)
        model.section = .diagnostics
        model.refresh()
        #expect(actions.isEmpty)
        model.section = .general
        model.refresh()
        #expect(actions == [.checkLocalUpdate])
    }

    @Test func settingsSeparateDiskRunningAndVerifiedRevisionsWithoutAnInstallAction() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = MenuState()
        state.buildStamp = try #require(
            AppBuildStamp(revision: installed, verificationRevision: nil)
        )
        func entries(at time: Date) -> [MenuEntry] {
            SettingsSection.general.entries(for: state, now: time)
        }
        #expect(entries(at: now).count == 1)
        state.localUpdate = .checking
        #expect(
            entries(at: now).contains(
                .button(
                    MenuButton(
                        title: "Check for Local Updates",
                        action: .checkLocalUpdate,
                        isEnabled: false
                    )
                )
            )
        )
        state.localUpdate = .finished(.empty)
        #expect(entries(at: now).contains(.info("No local update staged")))
        state.localUpdate = .finished(.onDisk(revision: candidate))
        #expect(
            entries(at: now).contains(.info("Running Recall \(RecallVersion.current) (1234abcd)"))
        )
        #expect(entries(at: now).contains(.info("Installed on disk · 5678efab")))
        state.localUpdate = .finished(
            .verified(revision: candidate, checkedAt: now, expiresAt: now.addingTimeInterval(15))
        )
        let time = now.formatted(date: .omitted, time: .shortened)
        #expect(
            entries(at: now).contains(
                .info("Update 5678efab · Files verified at \(time)")
            )
        )
        let buttons = entries(at: now).compactMap { entry -> MenuAction? in
            guard case .button(let button) = entry else { return nil }
            return button.action
        }
        #expect(buttons == [.checkLocalUpdate])
        for offset in [-1.0, 15.0] {
            #expect(
                entries(at: now.addingTimeInterval(offset)).contains(
                    .info("Update needs a fresh check")
                )
            )
        }
        state.buildStamp = AppBuildStamp(revision: nil, verificationRevision: installed)
        #expect(entries(at: now).count == 1)
    }
}

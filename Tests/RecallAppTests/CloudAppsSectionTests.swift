import AppKit
import Testing

@testable import RecallApp

@MainActor
private final class StillRemote: RemoteSetupModel {
    var connection: RemoteSetupConnection?
    var proposed: String?
    var status = "Off"
    var checking = false
    var suspended = false
    var imagesEnabled = false
    var stopping = false
    var invalid = false
    var quitBlocked = false
    var lastHandshake: Date?
    var urlStatus = ""
    var copyStatus = ""
    var calls: [String] = []

    func setupClosed() { calls.append("closed") }
    func setupFocused() { calls.append("focused") }
    func checkRoute() -> Task<Void, Never>? {
        calls.append("check")
        return nil
    }
    func pair(images: Bool, full: Bool) { calls.append("pair") }
    func copyURL(_ expected: FunnelServer) { calls.append("copy url") }
    func copyAuthorization(for pairingID: UUID) { calls.append("copy key") }
    func stop() { calls.append("stop") }
    func retry() { calls.append("retry") }
}

@MainActor
struct CloudAppsSectionTests {
    private func settings(_ remote: StillRemote) -> SettingsModel {
        let settings = SettingsModel(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            usage: { nil },
            handle: { _ in Issue.record("Looking must not change a setting") }
        )
        settings.remote = remote
        return settings
    }

    @Test func passingOverTheSectionOrFindingItTouchesNothing() {
        let remote = StillRemote()
        let settings = settings(remote)
        settings.present(.aiApps, state: MenuState())
        settings.section = .cloudApps
        settings.focused()
        settings.section = .hiddenApps
        settings.query = "grok"
        settings.openMatch()
        #expect(settings.section == .cloudApps && settings.mark?.item == .remoteMCP)
        #expect(settings.page == nil && remote.calls.isEmpty)
        settings.openRemote()
        #expect(settings.page == .remoteMCP && remote.calls == ["focused"])
        settings.closePage()
        #expect(settings.section == .cloudApps && remote.calls == ["focused", "closed"])
    }

    private func paired(verified: Bool) -> RemoteSetupConnection {
        RemoteSetupConnection(
            host: "desk.example.ts.net",
            verifiedHost: verified ? "desk.example.ts.net" : nil,
            images: false,
            fullImages: false
        )
    }

    @Test func withoutAPairingItSaysSoAndKeepsAnythingLeftOver() {
        let remote = StillRemote()
        for status in ["Off", "Checking Tailscale…", "Proposed URL"] {
            remote.status = status
            remote.checking = status.hasPrefix("Checking")
            #expect(CloudAppsSection.state(of: remote) == "Not set up")
        }
        remote.checking = false
        let left = "Access revoked. Recall couldn’t remove the unused Keychain item."
        remote.status = left
        #expect(CloudAppsSection.state(of: remote) == "Not set up. \(left)")
    }

    @Test func lookingAtAnAddressStillReadsAsNotSetUp() async {
        let remote = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: { "desk.example.ts.net" }
        )
        remote.update(suspended: false, images: false)
        #expect(CloudAppsSection.state(of: remote) == "Not set up")
        let check = remote.checkRoute()
        #expect(remote.checking && CloudAppsSection.state(of: remote) == "Not set up")
        await check?.value
        #expect(remote.server != nil && CloudAppsSection.state(of: remote) == "Not set up")
        remote.setupClosed()
        #expect(remote.server == nil && CloudAppsSection.state(of: remote) == "Not set up")
    }

    @Test func aPauseNeverHidesABrokenRoute() {
        let remote = StillRemote()
        remote.connection = paired(verified: true)
        remote.status = "Route ready"
        #expect(CloudAppsSection.state(of: remote) == "On")
        remote.suspended = true
        #expect(CloudAppsSection.state(of: remote) == "Paused")
        remote.connection = paired(verified: false)
        let blocked = "Access blocked. Check Tailscale and retry stopping the route."
        for status in [blocked, FunnelProblem.differentHost.message, "Starting…"] {
            remote.status = status
            remote.suspended = true
            #expect(CloudAppsSection.state(of: remote) == "Paused. \(status)")
            remote.suspended = false
            #expect(CloudAppsSection.state(of: remote) == status)
        }
    }

    @Test func stoppingAnUnreadablePairingAndAFailedQuitShowTheirOwnStatus() {
        let remote = StillRemote()
        remote.stopping = true
        let leaving: [(String, RemoteSetupConnection?)] = [
            ("Off", nil), ("Route ready", paired(verified: true)),
        ]
        for (status, connection) in leaving {
            remote.status = status
            remote.connection = connection
            #expect(CloudAppsSection.state(of: remote) == "Stopping…")
        }
        for change in 0..<3 {
            remote.stopping = change == 0
            remote.invalid = change == 1
            remote.quitBlocked = change == 2
            remote.status = "Something is wrong"
            for suspended in [false, true] {
                remote.suspended = suspended
                for connection in [nil, paired(verified: false)] {
                    remote.connection = connection
                    #expect(CloudAppsSection.state(of: remote) == "Something is wrong")
                }
            }
        }
    }

    @Test func theStateNeverShowsTheAddress() {
        let remote = StillRemote()
        remote.proposed = "desk.example.ts.net"
        #expect(!CloudAppsSection.state(of: remote).contains("desk"))
        remote.connection = paired(verified: true)
        for suspended in [false, true] {
            remote.suspended = suspended
            #expect(!CloudAppsSection.state(of: remote).contains("desk"))
        }
    }

    @Test func theDrawnSectionStartsNothingUntilItsButtonIsPressed() async throws {
        for isPaired in [false, true] {
            let remote = StillRemote()
            if isPaired {
                remote.connection = paired(verified: true)
                remote.status = "Route ready"
            }
            let opened = try SetupPanel(remote, frame: "cloud-page-\(isPaired)")
            defer { opened.controller.dismiss() }
            opened.settings.closePage()
            remote.calls = []
            let window = try #require(opened.controller.window)
            let section = try await opened.showing(window, "cloud-section-\(isPaired)")
            let button = isPaired ? "Manage Remote MCP" : "Set up Remote MCP"
            #expect(section.contains(isPaired ? "On" : "Not set up"))
            #expect(section.contains(CloudAppsSection.note))
            #expect(remote.calls.isEmpty && opened.settings.page == nil)
            #expect(section.press(button))
            #expect(opened.settings.page == .remoteMCP && remote.calls == ["focused"])
        }
    }

    @Test func theNoteSaysWhoGetsInWhatTheySeeAndHowToStop() {
        for part in [
            "anyone with the copied key", "all shared history", "public address",
            "screen text and speech", "saved screen images", "even after a restart",
            "Stop and Revoke", "every warning",
        ] {
            #expect(CloudAppsSection.note.contains(part), "\(part)")
        }
    }
}

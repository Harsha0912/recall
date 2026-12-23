import SwiftUI

struct CloudAppsSection: View {
    let remote: any RemoteSetupModel
    var mark: SettingsMark?
    let open: () -> Void

    var body: some View {
        Section {
            LabeledContent("Remote MCP") {
                Text(Self.state(of: remote))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .marked(.remoteMCP, mark)
            Button(
                remote.connection == nil && !remote.invalid ? "Set Up…" : "Manage…",
                action: open
            )
            .accessibilityLabel(
                remote.connection == nil && !remote.invalid
                    ? "Set up Remote MCP" : "Manage Remote MCP"
            )
        } footer: {
            SettingsNote(Self.note)
        }
    }

    static let note =
        "Once set up, anyone with the copied key can search all shared history through a public address, including screen text and speech, and saved screen images if you include them. Images don’t work yet: if you include them, that takes effect with a later update. Access stays on, even after a restart, until you choose Stop and Revoke. It works while this Mac is online, awake, unlocked and recording. You see every warning and choose before anything opens."

    static func state(of remote: any RemoteSetupModel) -> String {
        let status = remote.status
        if remote.quitBlocked || remote.invalid { return status }
        if remote.stopping {
            return ["Off", "Route ready"].contains(status) ? "Stopping…" : status
        }
        if remote.connection == nil {
            let ordinary = ["Off", "Proposed URL", "Checking Tailscale…"]
            return ordinary.contains(status) ? "Not set up" : "Not set up. \(status)"
        }
        if remote.suspended {
            return ["Off", "Route ready"].contains(status) ? "Paused" : "Paused. \(status)"
        }
        return status == "Route ready" ? "On" : status
    }
}

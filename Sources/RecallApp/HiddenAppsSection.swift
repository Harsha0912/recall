import AppKit
import RecallCore
import SwiftUI

struct HiddenAppsSection: View {
    let model: SettingsModel

    var body: some View {
        let expiry = model.hiddenApps.compactMap(\.until).min()
        Section("Active screen filters") {
            if model.hiddenAppsUnavailable {
                Text("Could not read the screen filters. Check config.json and try again.")
                Button("Retry") { model.refresh() }
            } else if model.hiddenApps.isEmpty {
                Text(
                    "No active filters. Open Recall’s menu while using an app to hide its screen data."
                )
            } else {
                ForEach(model.hiddenApps, id: \.bundleID) { rule in
                    row(for: rule)
                }
            }
        }
        .task(id: expiry) {
            guard let expiry else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                if model.section == .hiddenApps { model.refresh() }
            } catch {}
        }
    }

    private func row(for rule: ActiveAppHide) -> some View {
        let app = FrontApp(
            name: NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleID)
                .map { FileManager.default.displayName(atPath: $0.path) } ?? rule.bundleID,
            bundleID: rule.bundleID
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: app.name).fontWeight(.medium)
            if app.name != rule.bundleID {
                Text(verbatim: rule.bundleID).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: rule.expiryLabel)
            HStack {
                Menu("Change Duration") {
                    ForEach(AppHideDuration.allCases, id: \.menuTitle) { duration in
                        Button(duration.menuTitle) { model.handle(.setAppHide(app, duration)) }
                    }
                }
                .fixedSize()
                .accessibilityLabel("Change duration for \(app.name)")
                Button("Remove") { model.handle(.setAppHide(app, nil)) }
                    .accessibilityLabel("Remove screen filter for \(app.name)")
            }
        }
    }
}

extension ActiveAppHide {
    var expiryLabel: String {
        guard let until else { return "Always" }
        return "Until \(until.formatted(date: .abbreviated, time: .shortened))"
    }
}

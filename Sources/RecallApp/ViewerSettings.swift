import SwiftUI

struct ViewerSettings: View {
    let model: SettingsModel
    let back: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.page == nil {
                    Button(action: back) {
                        Label("Search", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help("Return to Search (Escape)")
                    .accessibilityIdentifier("recall.settings.search")
                } else if !model.cleaningUp {
                    Button(action: model.closePage) {
                        Label(SettingsSection.aiApps.rawValue, systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help("Back to AI Apps (Escape)")
                    .accessibilityLabel("Back to AI Apps")
                    .accessibilityIdentifier("recall.settings.back")
                }
                Spacer()
                if model.page == nil || model.cleaningUp {
                    Button(action: close) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close Quick Search (⌘W)")
                    .accessibilityLabel("Close Quick Search")
                }
            }
            .overlay { Text("Settings").font(.headline) }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .frame(height: 58)
            Divider()
            SettingsView(model: model)
        }
    }
}

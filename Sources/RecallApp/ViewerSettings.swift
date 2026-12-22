import SwiftUI

struct ViewerSettings: View {
    let model: SettingsModel
    let back: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: back) {
                    Label("Search", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .help("Return to Search (Escape)")
                .accessibilityIdentifier("recall.settings.search")
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close Quick Search (⌘W)")
                .accessibilityLabel("Close Quick Search")
            }
            .overlay { Text("Settings").font(.headline) }
            .padding(.leading, PanelMetrics.edge)
            .padding(.trailing, PanelMetrics.trailing)
            .frame(height: PanelMetrics.header)
            .background(PanelDragArea())
            Divider()
            SettingsView(model: model)
        }
    }
}

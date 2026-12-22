import SwiftUI

enum PanelMetrics {
    static let edge: CGFloat = 20
    static let header: CGFloat = 60
    static let control: CGFloat = 28
    static let gap: CGFloat = 12
    static let tight: CGFloat = 4
    static let back: CGFloat = 44
    static let sidebar: CGFloat = 196
    static let corner: CGFloat = 21
    static let lift: CGFloat = 10
    static let grip: CGFloat = 12

    static var trailing: CGFloat { edge + control + gap }
}

struct PanelIconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelIconLabel(configuration: configuration)
    }
}

private struct PanelIconLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    private var fill: Double {
        guard enabled else { return 0 }
        return configuration.isPressed ? 0.14 : hovered ? 0.07 : 0
    }

    var body: some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: PanelMetrics.control, height: PanelMetrics.control)
            .background(
                .primary.opacity(fill),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct SettingsNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(.subheadline)
            .foregroundStyle(.primary.opacity(0.72))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

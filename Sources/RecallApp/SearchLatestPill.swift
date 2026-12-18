import SwiftUI

@MainActor
struct SearchLatestPill: View {
    let offer: SearchPanelModel.LatestOffer
    var busy = false
    let action: @MainActor () -> Void

    static func title(_ offer: SearchPanelModel.LatestOffer) -> String {
        switch offer {
        case .top: "Latest"
        case .arrivals(let arrivals): "\(arrivals.count)\(arrivals.more ? "+" : "") new"
        }
    }

    static func detail(_ offer: SearchPanelModel.LatestOffer) -> String {
        guard case .arrivals(let arrivals) = offer else { return "Jump to the latest moments" }
        if arrivals.more { return "Show \(arrivals.count) or more new moments" }
        return arrivals.count == 1 ? "Show 1 new moment" : "Show \(arrivals.count) new moments"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold))
                Text(Self.title(offer)).monospacedDigit()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Color.accentColor, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .help(Self.detail(offer))
        .accessibilityLabel(Self.detail(offer))
        .accessibilityIdentifier("recall.search.latest")
    }
}

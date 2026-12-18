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
        case .loading(let loaded): "Loading \(loaded)…"
        case .failed: "Try again"
        }
    }

    static func detail(_ offer: SearchPanelModel.LatestOffer) -> String {
        switch offer {
        case .top: return "Jump to the latest moments"
        case .loading: return "Loading new moments. Click to stop"
        case .failed: return "New moments could not be loaded. Try again"
        case .arrivals(let arrivals):
            if arrivals.more { return "Show \(arrivals.count) or more new moments" }
            return arrivals.count == 1
                ? "Show 1 new moment" : "Show \(arrivals.count) new moments"
        }
    }

    private var symbol: String {
        switch offer {
        case .loading: "xmark"
        case .failed: "arrow.clockwise"
        case .top, .arrivals: "arrow.up"
        }
    }

    private var stoppable: Bool {
        if case .loading = offer { true } else { false }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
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
        .disabled(busy && !stoppable)
        .help(Self.detail(offer))
        .accessibilityLabel(Self.detail(offer))
        .accessibilityIdentifier("recall.search.latest")
    }
}

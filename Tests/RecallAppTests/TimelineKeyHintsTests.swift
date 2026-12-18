import AppKit
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
private func width(_ hints: TimelineKeyHints, in proposal: CGFloat) -> CGFloat {
    NSHostingController(rootView: hints)
        .sizeThatFits(in: CGSize(width: proposal, height: 100))
        .width
}

@MainActor @Test func keyHintsGiveWayBeforeTheControlsDo() {
    let hints = TimelineKeyHints(
        full: [.init("space", "Play"), .init("← →", "Scrub"), .init("↑ ↓", "Moment")]
            + [.init("F", "Expand"), .init("M", "Sound"), .init("esc", "Back")],
        short: [.init("space", "Play"), .init("M", "Sound"), .init("esc", "Back")]
    )
    let full = width(hints, in: 2_000)
    let short = width(hints, in: full - 1)
    let none = width(hints, in: short - 1)

    #expect(full > 300 && full < 640)
    #expect(width(hints, in: 1_144 - 400) == full)
    #expect(short > 0 && short < full - 100)
    #expect(none < 1)
    #expect(width(hints, in: 0) < 1)
}

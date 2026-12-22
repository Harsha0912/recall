import SwiftUI
import Testing

@testable import RecallApp

@MainActor
@Test(arguments: [24, 48] as [CGFloat])
func theLogoTakesUpOnlyItsTile(side: CGFloat) {
    let size = NSHostingController(rootView: RecallLogo(side: side))
        .sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
    #expect(size == CGSize(width: side, height: side))
}

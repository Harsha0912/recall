import AppKit
import SwiftUI

struct RecallLogo: View {
    static let tileShare: CGFloat = 824 / 1_024

    var side: CGFloat = 48

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: side / Self.tileShare, height: side / Self.tileShare)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

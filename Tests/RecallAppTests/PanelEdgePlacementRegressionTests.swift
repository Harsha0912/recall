import AppKit
import Testing

@testable import RecallApp

@MainActor @Test func aPanelCentredOverAMenuBarStaysOnThatDisplay() throws {
    let left = PanelDisplay(
        id: 1,
        visible: NSRect(x: 0, y: 0, width: 1440, height: 875),
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900)
    )
    let right = PanelDisplay(id: 2, visible: NSRect(x: 1440, y: 0, width: 1920, height: 1080))
    let size = PanelPlaces.size
    let moved = NSRect(
        x: 1439 - size.width / 2,
        y: 890 - size.height / 2,
        width: size.width,
        height: size.height
    )

    for displays in [[left, right], [right, left]] {
        let fitted = try #require(PanelPlaces.fitted(moved, among: displays))
        #expect(fitted.display == left)
        #expect(fitted.frame.size == size)
        #expect(left.visible.insetBy(dx: 10, dy: 10).contains(fitted.frame))
    }
}

import AppKit
import Testing
import os

@testable import RecallScreen

private typealias Shown = OSAllocatedUnfairLock<DisplayLayout?>

private func layout(_ ids: [UInt32], width: CGFloat = 1_440, pixels: Int = 2_880) -> DisplayLayout {
    DisplayLayout(
        displays: Dictionary(
            uniqueKeysWithValues: ids.enumerated().map { index, id in
                (
                    id,
                    DisplayLayout.Display(
                        frame: CGRect(x: CGFloat(index) * width, y: 0, width: width, height: 900),
                        pixelWidth: pixels,
                        pixelHeight: 1_800
                    )
                )
            }
        )
    )
}

private struct Rig {
    let shown: Shown
    let stops = OSAllocatedUnfairLock<[String]>(initialState: [])
    let center = NotificationCenter()
    let source = ScreenCaptureFrameSource()
    let watch: DisplayWatch
    let places: [UInt32: CGRect]

    init(_ start: DisplayLayout?, recording recorded: DisplayLayout) {
        let shown = Shown(initialState: start)
        self.shown = shown
        watch = DisplayWatch(read: { shown.withLock { $0 } })
        places = recorded.displays.mapValues(\.frame)
    }

    func show(_ next: DisplayLayout?) { shown.withLock { $0 = next } }

    func listen() async {
        let stops = stops
        await source.watchDisplays(watch, recording: places, center: center) { reason in
            stops.withLock { $0.append(reason) }
        }
    }

    func announce() {
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    var reasons: [String] { stops.withLock { $0 } }
}

@Test func aDisplayThatAppearsWhileCaptureStartsRestartsIt() async {
    let rig = Rig(layout([1]), recording: layout([1]))
    rig.show(layout([1, 2]))
    await rig.listen()
    #expect(rig.reasons == [ScreenCaptureFrameSource.displaysChanged])
}

@Test func anAnnouncementWithoutAChangeOfDisplaysKeepsCaptureRunning() async {
    let rig = Rig(layout([1, 2]), recording: layout([1, 2]))
    await rig.listen()
    rig.announce()
    rig.announce()
    #expect(rig.reasons.isEmpty)
}

@Test(arguments: [
    layout([1]), layout([1, 2, 3]), layout([1, 3]), layout([2, 1]),
    layout([1, 2], width: 1_280), layout([1, 2], pixels: 1_440), nil,
])
func everyChangeOfTheDisplaysRestartsCapture(next: DisplayLayout?) async {
    let rig = Rig(layout([1, 2]), recording: layout([1, 2]))
    await rig.listen()
    rig.show(next)
    rig.announce()
    #expect(rig.reasons == [ScreenCaptureFrameSource.displaysChanged])
}

@Test func aDisplayThatIsNotRecordedRestartsCaptureAtTheNextMessage() async {
    let rig = Rig(layout([1, 2]), recording: layout([1]))
    await rig.listen()
    #expect(rig.reasons.isEmpty)
    rig.announce()
    #expect(rig.reasons == [ScreenCaptureFrameSource.displaysChanged])
}

@Test func aDisplayRecordedAtAnotherPlaceRestartsCaptureAtTheNextMessage() async {
    let rig = Rig(layout([1, 2]), recording: layout([2, 1]))
    await rig.listen()
    #expect(rig.reasons.isEmpty)
    rig.announce()
    #expect(rig.reasons == [ScreenCaptureFrameSource.displaysChanged])
}

@Test func displaysThatCannotBeReadDoNotRestartCaptureAtEveryStart() async {
    let rig = Rig(nil, recording: layout([1]))
    await rig.listen()
    #expect(rig.reasons.isEmpty)
    rig.announce()
    #expect(rig.reasons == [ScreenCaptureFrameSource.displaysChanged])
}

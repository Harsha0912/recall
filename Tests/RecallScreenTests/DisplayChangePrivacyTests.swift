import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

@Test(arguments: [true, false])
func replacingADisplayDuringAFilterUpdateReleasesOnlyNewlyProtectedFrames(
    oldUpdateSucceeded: Bool
) async {
    let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 700)
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(write: { _ in }),
        listWindows: { [] }
    )
    let original = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [])
    let pending = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [7])
    let replacement = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [7, 8])

    await flow.started(plan: original, displays: [1])
    _ = flow.arrived(squareFrame(x: 0, at: 1), onDisplayAt: bounds)
    let stale = await flow.surveyed(startedAt: .now, plan: pending, displays: [1]) { _ in
        await flow.stopped()
        _ = flow.arrived(squareFrame(x: 5, at: 1.5), onDisplayAt: bounds)
        await flow.started(plan: replacement, displays: [2])
        _ = flow.arrived(squareFrame(x: 10, at: 2, displayID: 2), onDisplayAt: bounds)
        return oldUpdateSucceeded
    }
    #expect(stale.released.isEmpty)
    #expect(stale.retryIn == nil)
    #expect(!stale.filterChanged)

    _ = flow.arrived(squareFrame(x: 20, at: 3, displayID: 2), onDisplayAt: bounds)
    let current = await flow.surveyed(startedAt: .now, plan: replacement, displays: [2]) { _ in
        true
    }
    #expect(current.released.map(\.capturedAt) == [moment(2), moment(3)])
    for frame in current.released {
        #expect(frame.displayID == 2)
        #expect(frame.filter?.hides(windowID: 8, processID: 10) == true)
        #expect(frame.filter?.hides(windowID: 9, processID: 10) == false)
    }
}

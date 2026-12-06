import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private func picture(width: Int, height: Int, magenta: CGRect) -> CGImage? {
    guard
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { return nil }
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
    context.fill(
        CGRect(
            x: magenta.minX,
            y: CGFloat(height) - magenta.maxY,
            width: magenta.width,
            height: magenta.height
        )
    )
    return context.makeImage()
}

@Test func magentaIsCountedInsideTheWindowAndElsewhereApart() throws {
    let image = try #require(
        picture(width: 100, height: 50, magenta: CGRect(x: 60, y: 0, width: 40, height: 10))
    )

    let count = MagentaCount(image: image, area: CGRect(x: 10, y: 20, width: 20, height: 20))

    #expect(count.inside == 0)
    #expect(abs(count.outside - 400.0 / 4_600.0) < 0.000_1)
}

@Test func aFullyDrawnWindowCountsAsAllMagenta() throws {
    let area = CGRect(x: 10, y: 20, width: 20, height: 20)
    let image = try #require(picture(width: 100, height: 50, magenta: area))

    let count = MagentaCount(image: image, area: area)

    #expect(count.inside == 1)
    #expect(count.outside == 0)
}

@Test func aWindowFrameMapsOntoTheScreenshotPixels() throws {
    let image = try #require(picture(width: 200, height: 100, magenta: .zero))

    let rect = ExclusionCheck.pixelRect(
        of: CGRect(x: 1_010, y: 20, width: 40, height: 10),
        on: CGRect(x: 1_000, y: 0, width: 100, height: 50),
        in: image
    )

    #expect(rect == CGRect(x: 20, y: 40, width: 80, height: 20))
}

@Test func aPrivateTitleLeavesOutAWindowOfAnIncludedProcess() {
    let plan = CaptureFilterPlan.make(
        apps: [ScreenApp(processID: 30, bundleID: "")],
        windows: [
            ScreenWindow(windowID: 300, processID: 30, title: ExclusionCheck.windowTitle),
            ScreenWindow(windowID: 301, processID: 30, title: "Notes"),
        ],
        exclusions: .defaults,
        ownProcessID: -1
    )

    #expect(plan.includedProcessIDs == [30])
    #expect(plan.exceptedWindowIDs == [300])
}

@Test func theCheckLeavesItsWindowOutTheWayAnExcludedAppIsLeftOut() throws {
    let recall = "io.github.harsha0912.recall"
    let apps = [
        ScreenApp(processID: 30, bundleID: recall),
        ScreenApp(processID: 31, bundleID: recall),
        ScreenApp(processID: 32, bundleID: "com.apple.Notes"),
    ]
    let windows = [
        ScreenWindow(windowID: 300, processID: 30, title: ExclusionCheck.windowTitle),
        ScreenWindow(windowID: 310, processID: 31, title: "Recall"),
        ScreenWindow(windowID: 320, processID: 32, title: "Groceries"),
    ]

    let plans = ExclusionCheck.plans(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 30,
        windowID: 300,
        ownerBundleID: recall,
        browserReads: BrowserWindowReads()
    )

    let excluded = try #require(plans[.excludedApp])
    #expect(excluded.includedProcessIDs == [32])
    #expect(excluded.exceptedWindowIDs.isEmpty)
    let byWindow = try #require(plans[.windowID])
    #expect(byWindow.includedProcessIDs == [30, 31, 32])
    #expect(byWindow.exceptedWindowIDs == [300])
    let ownProcess = try #require(plans[.ownProcessOnly])
    #expect(ownProcess.includedProcessIDs == [31, 32])
    let doubled = try #require(plans[.excludedAppAndWindow])
    #expect(doubled.includedProcessIDs == [32])
    #expect(doubled.exceptedWindowIDs == [300])
    #expect(ExclusionCheck.sameBundle(as: recall, in: apps, besides: 30) == [31])
}

@Test func theCheckHasNoExcludedAppRouteWithoutABundleID() {
    let plans = ExclusionCheck.plans(
        apps: [ScreenApp(processID: 30, bundleID: "")],
        windows: [ScreenWindow(windowID: 300, processID: 30, title: ExclusionCheck.windowTitle)],
        exclusions: .defaults,
        ownProcessID: 30,
        windowID: 300,
        ownerBundleID: "",
        browserReads: BrowserWindowReads()
    )

    #expect(plans[.excludedApp] == nil)
    #expect(plans[.excludedAppAndWindow] == nil)
    #expect(plans[.windowID]?.exceptedWindowIDs == [300])
}

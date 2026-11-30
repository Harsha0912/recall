import CoreGraphics
import RecallCore

/// Which apps and windows the screen capture may see, worked out from the
/// running apps, their windows, the browser addresses we could read and the
/// exclusion list.
///
/// ScreenCaptureKit builds the picture from this, so excluded pixels never
/// exist, not even in memory. We list the apps to *include* instead of the
/// apps to leave out: an app launched after the filter was built is then
/// missing from the video until the next update, never recorded by
/// mistake. `ScreenCaptureFrameSource` updates the filter when apps launch.
///
/// Browser windows fail closed, in front or not: one stays in the picture
/// only when we read its page address and the site is allowed. A private
/// window, a blocked site, a page whose address we could not read and a
/// window that is not on screen are all left out.
///
/// This is a plain function of plain values, so tests check it without
/// ScreenCaptureKit or the Screen Recording permission.
public struct CaptureFilterPlan: Equatable, Sendable {
    /// Apps whose windows may appear in the video.
    public var includedProcessIDs: Set<Int32>
    /// Windows of included apps to leave out anyway: private windows, and
    /// browser windows we could not clear.
    public var exceptedWindowIDs: Set<UInt32>
    /// Included apps that are browsers.
    public var browserProcessIDs: Set<Int32> = []
    /// Browser windows that stay in the picture, with the window title they
    /// had when their address was checked. A new title may mean a new page,
    /// so `CaptureGate` holds frames back until the address is checked again.
    public var clearedBrowserWindows: [UInt32: String] = [:]

    public init(includedProcessIDs: Set<Int32>, exceptedWindowIDs: Set<UInt32>) {
        self.includedProcessIDs = includedProcessIDs
        self.exceptedWindowIDs = exceptedWindowIDs
    }

    /// Leaves out every app on the exclusion list, Recall itself
    /// (`ownProcessID`), every window whose title marks it as private, and
    /// every browser window that `browserURLs` does not clear.
    ///
    /// - Parameter browserURLs: The page address read from each browser
    ///   window, by window ID. A window missing here is left out.
    public static func make(
        apps: [ScreenApp],
        windows: [ScreenWindow],
        exclusions: ExclusionList,
        ownProcessID: Int32,
        browserURLs: [UInt32: String] = [:]
    ) -> CaptureFilterPlan {
        var plan = CaptureFilterPlan(includedProcessIDs: [], exceptedWindowIDs: [])
        var bundleIDs: [Int32: String] = [:]
        for app in apps where app.processID != ownProcessID {
            let blocked = exclusions.exclusionReason(
                bundleID: app.bundleID,
                windowTitle: "",
                url: nil
            )
            if blocked == nil {
                plan.includedProcessIDs.insert(app.processID)
                bundleIDs[app.processID] = app.bundleID
                if BrowserURLReader.isBrowser(bundleID: app.bundleID) {
                    plan.browserProcessIDs.insert(app.processID)
                }
            }
        }
        for window in windows {
            guard let bundleID = bundleIDs[window.processID] else { continue }
            let isBrowser = plan.browserProcessIDs.contains(window.processID)
            let url = isBrowser ? browserURLs[window.windowID] : nil
            let reason =
                isBrowser
                ? ScreenPrivacy.reason(
                    bundleID: bundleID,
                    windowTitle: window.title,
                    url: url,
                    exclusions: exclusions
                )
                : exclusions.exclusionReason(
                    bundleID: bundleID,
                    windowTitle: window.title,
                    url: nil
                )
            if reason != nil {
                plan.exceptedWindowIDs.insert(window.windowID)
            } else if isBrowser {
                plan.clearedBrowserWindows[window.windowID] = window.title
            }
        }
        return plan
    }
}

/// A running app as the capture filter sees it.
public struct ScreenApp: Equatable, Sendable {
    public var processID: Int32
    /// Empty for system processes that have none.
    public var bundleID: String

    public init(processID: Int32, bundleID: String) {
        self.processID = processID
        self.bundleID = bundleID
    }
}

/// A window as the capture filter sees it.
public struct ScreenWindow: Equatable, Sendable {
    public var windowID: UInt32
    /// The app that owns it.
    public var processID: Int32
    public var title: String
    /// Where it is, in screen points with the origin at the top left of the
    /// main display, the same space Accessibility uses.
    public var frame: CGRect
    public var isOnScreen: Bool
    public var layer: Int

    public init(
        windowID: UInt32,
        processID: Int32,
        title: String,
        frame: CGRect = .zero,
        isOnScreen: Bool = true,
        layer: Int = 0
    ) {
        self.windowID = windowID
        self.processID = processID
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.layer = layer
    }

    static let normalMinimumSide: CGFloat = 100

    var isNormal: Bool {
        layer == 0 && frame.width >= Self.normalMinimumSide
            && frame.height >= Self.normalMinimumSide
    }
}

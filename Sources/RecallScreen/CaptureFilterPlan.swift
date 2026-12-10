import RecallCore

/// Which apps and windows the screen capture may see, worked out from the
/// running apps and the exclusion list.
///
/// ScreenCaptureKit builds the picture from this, so excluded pixels never
/// exist, not even in memory. We list the apps to *include* instead of the
/// apps to leave out: an app launched after the filter was built is then
/// missing from the video until the next update, never recorded by
/// mistake. `ScreenCaptureFrameSource` updates the filter when apps launch.
///
/// This is a plain function of plain values, so tests check it without
/// ScreenCaptureKit or the Screen Recording permission.
public struct CaptureFilterPlan: Equatable, Sendable {
    /// Apps whose windows may appear in the video.
    public var includedProcessIDs: Set<Int32>
    /// Windows of included apps to leave out anyway: private browser windows.
    public var exceptedWindowIDs: Set<UInt32>

    public init(includedProcessIDs: Set<Int32>, exceptedWindowIDs: Set<UInt32>) {
        self.includedProcessIDs = includedProcessIDs
        self.exceptedWindowIDs = exceptedWindowIDs
    }

    /// Leaves out every app on the exclusion list, Recall itself
    /// (`ownProcessID`), and every window whose title marks it as private.
    public static func make(
        apps: [ScreenApp],
        windows: [ScreenWindow],
        exclusions: ExclusionList,
        ownProcessID: Int32
    ) -> CaptureFilterPlan {
        var included = Set<Int32>()
        var bundleIDs: [Int32: String] = [:]
        for app in apps where app.processID != ownProcessID {
            let blocked = exclusions.exclusionReason(
                bundleID: app.bundleID,
                windowTitle: "",
                url: nil
            )
            if blocked == nil {
                included.insert(app.processID)
                bundleIDs[app.processID] = app.bundleID
            }
        }
        var excepted = Set<UInt32>()
        for window in windows {
            guard let bundleID = bundleIDs[window.processID] else { continue }
            let reason = exclusions.exclusionReason(
                bundleID: bundleID,
                windowTitle: window.title,
                url: nil
            )
            if reason != nil {
                excepted.insert(window.windowID)
            }
        }
        return CaptureFilterPlan(includedProcessIDs: included, exceptedWindowIDs: excepted)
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

    public init(windowID: UInt32, processID: Int32, title: String) {
        self.windowID = windowID
        self.processID = processID
        self.title = title
    }
}

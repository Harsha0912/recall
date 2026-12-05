import CoreGraphics
import RecallCore

public struct CaptureFilterPlan: Equatable, Sendable {
    public var includedProcessIDs: Set<Int32>
    public var exceptedWindowIDs: Set<UInt32>
    public var browserProcessIDs: Set<Int32> = []
    public var clearedBrowserWindows: [UInt32: String] = [:]

    public init(includedProcessIDs: Set<Int32>, exceptedWindowIDs: Set<UInt32>) {
        self.includedProcessIDs = includedProcessIDs
        self.exceptedWindowIDs = exceptedWindowIDs
    }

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

public struct ScreenApp: Equatable, Sendable {
    public var processID: Int32
    public var bundleID: String
    public var name: String

    public init(processID: Int32, bundleID: String, name: String = "") {
        self.processID = processID
        self.bundleID = bundleID
        self.name = name
    }
}

public struct ScreenWindow: Equatable, Sendable {
    public var windowID: UInt32
    public var processID: Int32
    public var title: String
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

    static let floatingLayer = 3

    var mayShowAPage: Bool {
        guard title.isEmpty else { return true }
        return (0...Self.floatingLayer).contains(layer) && frame.width >= Self.normalMinimumSide
            && frame.height >= Self.normalMinimumSide
    }
}

import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

public enum ExclusionCheck {
    public static let windowTitle = "Recall exclusion check (Incognito)"

    public enum Route: CaseIterable, Equatable, Sendable {
        case everyApp
        case excludedApp
        case windowID
        case ownProcessOnly
        case excludedAppAndWindow

        public var decides: Bool {
            self == .excludedApp || self == .windowID
        }
    }

    public struct Shot: Equatable, Sendable {
        public var route: Route
        public var inside: Double
        public var includedApps: Int
        public var exceptedWindows: Int
        public var sameBundleIncluded: Bool

        public init(
            route: Route,
            inside: Double,
            includedApps: Int = 0,
            exceptedWindows: Int = 0,
            sameBundleIncluded: Bool = false
        ) {
            self.route = route
            self.inside = inside
            self.includedApps = includedApps
            self.exceptedWindows = exceptedWindows
            self.sameBundleIncluded = sameBundleIncluded
        }
    }

    public struct Result: Equatable, Sendable {
        public var foundWindow: Bool
        public var ownProcessID: Int32
        public var ownerProcessID: Int32
        public var ownerBundleID: String
        public var sameBundleProcessIDs: [Int32]
        public var shots: [Shot]
        public var elsewhere: Double

        public init(
            foundWindow: Bool,
            ownProcessID: Int32 = 0,
            ownerProcessID: Int32 = 0,
            ownerBundleID: String = "",
            sameBundleProcessIDs: [Int32] = [],
            shots: [Shot] = [],
            elsewhere: Double = 0
        ) {
            self.foundWindow = foundWindow
            self.ownProcessID = ownProcessID
            self.ownerProcessID = ownerProcessID
            self.ownerBundleID = ownerBundleID
            self.sameBundleProcessIDs = sameBundleProcessIDs
            self.shots = shots
            self.elsewhere = elsewhere
        }

        public func share(_ route: Route) -> Double? {
            shots.first { $0.route == route }?.inside
        }
    }

    public static func run(
        exclusions: ExclusionList = .defaults,
        detection: BrowserDetection = .shared
    ) async throws -> Result {
        let ownProcessID = ProcessInfo.processInfo.processIdentifier
        let content = try await SCShareableContent.everything()
        guard
            let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first
        else {
            throw FrameSourceError.noDisplays
        }
        guard
            let window = content.windows.first(where: {
                $0.owningApplication?.processID == ownProcessID && $0.title == windowTitle
            }),
            window.isOnScreen
        else {
            return Result(foundWindow: false, ownProcessID: ownProcessID)
        }
        let apps = content.screenApps(detection: detection)
        let windows = content.screenWindows()
        let owner = window.owningApplication
        let ownerBundleID = owner?.bundleIdentifier ?? ""
        let browsers = Set(
            apps.filter(\.isBrowser).map(\.processID)
        )
        let reads = BrowserWindowAddresses().reads(windows: windows, browserPIDs: browsers)
        let plans = Self.plans(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            windowID: window.windowID,
            ownerBundleID: ownerBundleID,
            browserReads: reads
        )
        let siblings = Self.sameBundle(as: ownerBundleID, in: apps, besides: ownProcessID)
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false
        var shots: [Shot] = []
        var elsewhere = 0.0
        for route in Route.allCases {
            let filter: SCContentFilter
            var shot = Shot(route: route, inside: 0)
            if route == .everyApp {
                filter = SCContentFilter(display: display, excludingWindows: [])
                shot.includedApps = apps.count
            } else if let plan = plans[route] {
                filter = content.filter(for: display, plan: plan)
                shot.includedApps = plan.includedProcessIDs.count
                shot.exceptedWindows = plan.exceptedWindowIDs.count
                shot.sameBundleIncluded = !plan.includedProcessIDs.isDisjoint(with: siblings)
            } else {
                continue
            }
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            let area = pixelRect(of: window.frame, on: display.frame, in: image)
            let count = MagentaCount(image: image, area: area)
            shot.inside = count.inside
            if route == .everyApp { elsewhere = count.outside }
            shots.append(shot)
        }
        return Result(
            foundWindow: true,
            ownProcessID: ownProcessID,
            ownerProcessID: owner?.processID ?? 0,
            ownerBundleID: ownerBundleID,
            sameBundleProcessIDs: siblings.sorted(),
            shots: shots,
            elsewhere: elsewhere
        )
    }

    static func plans(
        apps: [ScreenApp],
        windows: [ScreenWindow],
        exclusions: ExclusionList,
        ownProcessID: Int32,
        windowID: UInt32,
        ownerBundleID: String,
        browserReads: BrowserWindowReads
    ) -> [Route: CaptureFilterPlan] {
        let keepEveryProcess: Int32 = -1
        var plans: [Route: CaptureFilterPlan] = [:]
        if !ownerBundleID.isEmpty {
            var listed = exclusions
            listed.bundleIDs.insert(ownerBundleID)
            let excluded = CaptureFilterPlan.make(
                apps: apps,
                windows: windows,
                exclusions: listed,
                ownProcessID: keepEveryProcess,
                browserReads: browserReads
            )
            plans[.excludedApp] = excluded
            var doubled = excluded
            doubled.exceptedWindowIDs.insert(windowID)
            plans[.excludedAppAndWindow] = doubled
        }
        plans[.windowID] = CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: keepEveryProcess,
            browserReads: browserReads
        )
        plans[.ownProcessOnly] = CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            browserReads: browserReads
        )
        return plans
    }

    static func sameBundle(as bundleID: String, in apps: [ScreenApp], besides processID: Int32)
        -> Set<Int32>
    {
        guard !bundleID.isEmpty else { return [] }
        return Set(
            apps.filter {
                $0.processID != processID && $0.bundleID.lowercased() == bundleID.lowercased()
            }
            .map(\.processID)
        )
    }

    static func pixelRect(of frame: CGRect, on display: CGRect, in image: CGImage) -> CGRect {
        guard display.width > 0, display.height > 0 else { return .zero }
        let scaleX = CGFloat(image.width) / display.width
        let scaleY = CGFloat(image.height) / display.height
        return CGRect(
            x: (frame.minX - display.minX) * scaleX,
            y: (frame.minY - display.minY) * scaleY,
            width: frame.width * scaleX,
            height: frame.height * scaleY
        )
    }
}

struct MagentaCount: Equatable {
    var inside: Double
    var outside: Double

    init(image: CGImage, area: CGRect) {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        let box = area.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard drawn, !box.isNull else {
            self.init(inside: 0, outside: 0)
            return
        }
        var magentaInside = 0
        var magentaOutside = 0
        for row in 0..<height {
            for column in 0..<width {
                let index = (row * width + column) * 4
                guard
                    pixels[index] > 200 && pixels[index + 1] < 80 && pixels[index + 2] > 200
                else { continue }
                if box.contains(CGPoint(x: Double(column) + 0.5, y: Double(row) + 0.5)) {
                    magentaInside += 1
                } else {
                    magentaOutside += 1
                }
            }
        }
        let insideTotal = Int(box.width * box.height)
        let outsideTotal = width * height - insideTotal
        self.init(
            inside: insideTotal > 0 ? Double(magentaInside) / Double(insideTotal) : 0,
            outside: outsideTotal > 0 ? Double(magentaOutside) / Double(outsideTotal) : 0
        )
    }

    init(inside: Double, outside: Double) {
        self.inside = inside
        self.outside = outside
    }
}

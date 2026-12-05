import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

public enum ExclusionCheck {
    public static let windowTitle = "Recall exclusion check (Incognito)"

    public struct Result: Equatable, Sendable {
        public var foundWindow: Bool
        public var unfiltered: Double
        public var withoutProcess: Double
        public var withoutWindow: Double
        public var elsewhere: Double

        public init(
            foundWindow: Bool,
            unfiltered: Double = 0,
            withoutProcess: Double = 0,
            withoutWindow: Double = 0,
            elsewhere: Double = 0
        ) {
            self.foundWindow = foundWindow
            self.unfiltered = unfiltered
            self.withoutProcess = withoutProcess
            self.withoutWindow = withoutWindow
            self.elsewhere = elsewhere
        }
    }

    public static func run(exclusions: ExclusionList = .defaults) async throws -> Result {
        let ownProcessID = ProcessInfo.processInfo.processIdentifier
        let (content, processPlan) = try await CaptureSurvey(exclusions: exclusions).take()
        let windowPlan = CaptureSurvey(exclusions: exclusions, ownProcessID: -1).plan(of: content)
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
            return Result(foundWindow: false)
        }
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false
        let everyApp = SCContentFilter(display: display, excludingWindows: [])
        let shots = [
            everyApp,
            content.filter(for: display, plan: processPlan),
            content.filter(for: display, plan: windowPlan),
        ]
        var counts: [MagentaCount] = []
        for filter in shots {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            let area = pixelRect(of: window.frame, on: display.frame, in: image)
            counts.append(MagentaCount(image: image, area: area))
        }
        return Result(
            foundWindow: true,
            unfiltered: counts[0].inside,
            withoutProcess: counts[1].inside,
            withoutWindow: counts[2].inside,
            elsewhere: counts[0].outside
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

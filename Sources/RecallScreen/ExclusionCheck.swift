import CoreGraphics
import RecallCore
import ScreenCaptureKit

/// Proves on a real screen that the capture filter removes a window: the
/// caller shows a bright magenta window from its own process, then this
/// takes two screenshots of the main display.
///
/// The first includes every app, so the magenta must be there. The second
/// goes through Recall's own filter, which leaves out Recall's process the
/// same way it leaves out a password manager, so the magenta must be gone.
/// Needs the Screen Recording permission.
public enum ExclusionCheck {
    public struct Result: Sendable {
        /// Share of magenta pixels with nothing left out.
        public var unfiltered: Double
        /// Share of magenta pixels through Recall's filter. Should be 0.
        public var filtered: Double
    }

    public static func run(exclusions: ExclusionList = .defaults) async throws -> Result {
        let content = try await SCShareableContent.everything()
        guard
            let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first
        else {
            throw FrameSourceError.noDisplays
        }
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false

        let everyApp = SCContentFilter(display: display, excludingWindows: [])
        let recallFilter = content.filter(
            for: display,
            plan: content.capturePlan(exclusions: exclusions)
        )
        let unfiltered = try await SCScreenshotManager.captureImage(
            contentFilter: everyApp,
            configuration: configuration
        )
        let filtered = try await SCScreenshotManager.captureImage(
            contentFilter: recallFilter,
            configuration: configuration
        )
        return Result(
            unfiltered: magentaShare(of: unfiltered),
            filtered: magentaShare(of: filtered)
        )
    }

    /// The share of pixels that are clearly magenta (lots of red and blue,
    /// little green), counted on a quarter-size copy.
    static func magentaShare(of image: CGImage) -> Double {
        let width = max(1, image.width / 4)
        let height = max(1, image.height / 4)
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
        guard drawn else { return 0 }
        var magenta = 0
        for index in stride(from: 0, to: pixels.count, by: 4)
        where pixels[index] > 200 && pixels[index + 1] < 80 && pixels[index + 2] > 200 {
            magenta += 1
        }
        return Double(magenta) / Double(width * height)
    }
}

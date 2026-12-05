import CoreGraphics
import CoreVideo
import Foundation

public final class RecentFrames: WindowPixelSource, @unchecked Sendable {
    struct Kept {
        var frame: ScreenFrame
        var frontProcessID: Int32
    }

    public static let minimumSide = 32

    private let lock = NSLock()
    private var kept: [UInt32: Kept] = [:]
    private let displayBounds: @Sendable (UInt32) -> CGRect

    public init(displayBounds: @escaping @Sendable (UInt32) -> CGRect = { CGDisplayBounds($0) }) {
        self.displayBounds = displayBounds
    }

    public func keep(_ frame: ScreenFrame, frontProcessID: Int32?) {
        lock.withLock {
            guard let frontProcessID else {
                kept[frame.displayID] = nil
                return
            }
            kept[frame.displayID] = Kept(frame: frame, frontProcessID: frontProcessID)
        }
    }

    public func forget(displayID: UInt32) {
        lock.withLock { kept[displayID] = nil }
    }

    public func forgetAll() {
        lock.withLock { kept = [:] }
    }

    public func latestPictureTime(for request: WindowRequest) -> Date? {
        match(request)?.kept.frame.capturedAt
    }

    public func picture(for request: WindowRequest) -> WindowPicture? {
        guard let (kept, rect) = match(request),
            let image = LumaCrop.image(from: kept.frame.pixelBuffer, rect: rect)
        else { return nil }
        let width = request.place.frame.intersection(displayBounds(kept.frame.displayID)).width
        return WindowPicture(
            image: image,
            capturedAt: kept.frame.capturedAt,
            pixelsPerPoint: width > 0 ? Double(rect.width / width) : 1
        )
    }

    private func match(_ request: WindowRequest) -> (kept: Kept, rect: CGRect)? {
        let all = lock.withLock { kept }
        let center = CGPoint(x: request.place.frame.midX, y: request.place.frame.midY)
        for (displayID, entry) in all {
            let display = displayBounds(displayID)
            guard display.contains(center) else { continue }
            guard entry.frontProcessID == request.place.processID,
                entry.frame.capturedAt > request.notBefore,
                let rect = PixelCrop.rect(
                    window: request.place.frame,
                    display: display,
                    pixelWidth: entry.frame.width,
                    pixelHeight: entry.frame.height
                )
            else { return nil }
            return (entry, rect)
        }
        return nil
    }
}

public enum PixelCrop {
    public static func rect(
        window: CGRect,
        display: CGRect,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CGRect? {
        guard display.width > 0, display.height > 0 else { return nil }
        let visible = window.intersection(display)
        guard !visible.isNull else { return nil }
        let scaleX = CGFloat(pixelWidth) / display.width
        let scaleY = CGFloat(pixelHeight) / display.height
        let pixels = CGRect(
            x: (visible.minX - display.minX) * scaleX,
            y: (visible.minY - display.minY) * scaleY,
            width: visible.width * scaleX,
            height: visible.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        guard !pixels.isNull, Int(pixels.width) >= RecentFrames.minimumSide,
            Int(pixels.height) >= RecentFrames.minimumSide
        else { return nil }
        return pixels
    }
}

public enum LumaCrop {
    public static func image(from buffer: CVPixelBuffer, rect: CGRect) -> CGImage? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1,
            CVPixelBufferGetPixelFormatType(buffer) == PixelFormat.screen
        else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let planeWidth = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let planeHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let x = Int(rect.minX)
        let y = Int(rect.minY)
        let width = Int(rect.width)
        let height = Int(rect.height)
        guard x >= 0, y >= 0, width > 0, height > 0, x + width <= planeWidth,
            y + height <= planeHeight
        else { return nil }
        var bytes = Data(count: width * height)
        bytes.withUnsafeMutableBytes { destination in
            guard let target = destination.baseAddress else { return }
            for row in 0..<height {
                memcpy(
                    target + row * width,
                    base + (y + row) * rowBytes + x,
                    width
                )
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

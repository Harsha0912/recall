import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

public final class RecentFrames: WindowPixelSource, @unchecked Sendable {
    struct Kept {
        var frame: ScreenFrame
        var processID: Int32
        var windowTitle: String
    }

    public static let minimumSide = 32

    private let lock = NSLock()
    private var kept: [UInt32: Kept] = [:]
    private let displayBounds: @Sendable (UInt32) -> CGRect
    private let pixelsPerPoint: Double?

    public init(
        pixelsPerPoint: Double? = nil,
        displayBounds: @escaping @Sendable (UInt32) -> CGRect = { CGDisplayBounds($0) }
    ) {
        self.pixelsPerPoint = pixelsPerPoint
        self.displayBounds = displayBounds
    }

    public func keep(_ frame: ScreenFrame, processID: Int32?, windowTitle: String?) {
        lock.withLock {
            guard let processID, let windowTitle else {
                kept[frame.displayID] = nil
                return
            }
            kept[frame.displayID] = Kept(
                frame: frame,
                processID: processID,
                windowTitle: windowTitle
            )
        }
    }

    public func forget(displayID: UInt32) {
        lock.withLock { kept[displayID] = nil }
    }

    public func forgetAll() {
        lock.withLock { kept = [:] }
    }

    public var keptCount: Int { lock.withLock { kept.count } }

    public func latestPictureTime(for request: WindowRequest) -> Date? {
        match(request)?.kept.frame.capturedAt
    }

    public func picture(for request: WindowRequest) -> WindowPicture? {
        guard let (kept, rect) = match(request) else { return nil }
        let width = request.place.frame.intersection(displayBounds(kept.frame.displayID)).width
        let captured = width > 0 ? Double(rect.width / width) : 1
        let scale = pixelsPerPoint.map { min(1, $0 / captured) } ?? 1
        guard let image = LumaCrop.image(from: kept.frame.pixelBuffer, rect: rect, scale: scale)
        else { return nil }
        return WindowPicture(
            image: image,
            capturedAt: kept.frame.capturedAt,
            pixelsPerPoint: width > 0 ? Double(image.width) / Double(width) : 1
        )
    }

    private func match(_ request: WindowRequest) -> (kept: Kept, rect: CGRect)? {
        let all = lock.withLock { kept }
        let center = CGPoint(x: request.place.frame.midX, y: request.place.frame.midY)
        for (displayID, entry) in all {
            let display = displayBounds(displayID)
            guard display.contains(center) else { continue }
            guard entry.processID == request.place.processID,
                entry.windowTitle == request.windowTitle,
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
    public static func image(from buffer: CVPixelBuffer, rect: CGRect, scale: Double = 1)
        -> CGImage?
    {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1,
            CVPixelBufferGetPixelFormatType(buffer) == PixelFormat.screen
        else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let x = Int(rect.minX)
        let y = Int(rect.minY)
        let width = Int(rect.width)
        let height = Int(rect.height)
        guard x >= 0, y >= 0, width > 0, height > 0,
            x + width <= CVPixelBufferGetWidthOfPlane(buffer, 0),
            y + height <= CVPixelBufferGetHeightOfPlane(buffer, 0)
        else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var source = vImage_Buffer(
            data: base + y * rowBytes + x,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: rowBytes
        )
        let factor = min(1, max(0.1, scale))
        let outWidth = max(1, Int((Double(width) * factor).rounded()))
        let outHeight = max(1, Int((Double(height) * factor).rounded()))
        var bytes = Data(count: outWidth * outHeight)
        let copied = bytes.withUnsafeMutableBytes { destination -> Bool in
            var target = vImage_Buffer(
                data: destination.baseAddress,
                height: vImagePixelCount(outHeight),
                width: vImagePixelCount(outWidth),
                rowBytes: outWidth
            )
            let flags = vImage_Flags(kvImageNoFlags)
            let error =
                factor < 1
                ? vImageScale_Planar8(&source, &target, nil, flags)
                : vImageCopyBuffer(&source, &target, 1, flags)
            return error == kvImageNoError
        }
        guard copied, let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: outWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

public struct WindowPlace: Equatable, Sendable {
    public var processID: Int32
    public var frame: CGRect
    public var title: String

    public init(processID: Int32, frame: CGRect, title: String) {
        self.processID = processID
        self.frame = frame
        self.title = title
    }

    func isSameWindow(
        asListed listed: WindowPlace,
        withoutSoundMark: (String, Int32) -> String? = {
            SoundMark.removed(from: $0, processID: $1)
        }
    ) -> Bool {
        guard processID == listed.processID,
            BrowserWindowAddresses.isSamePlace(frame, listed.frame)
        else { return false }
        if title.isEmpty && listed.title.isEmpty { return true }
        return BrowserWindowAddresses.titleMatches(
            accessibility: title,
            windowList: listed.title,
            withoutSoundMark: withoutSoundMark(listed.title, processID)
        )
    }
}

public struct WindowRequest: Equatable, Sendable {
    public var windowID: UInt32
    public var place: WindowPlace
    public var notBefore: Date

    public init(windowID: UInt32, place: WindowPlace, notBefore: Date) {
        self.windowID = windowID
        self.place = place
        self.notBefore = notBefore
    }
}

public struct WindowPicture: @unchecked Sendable {
    public var image: CGImage
    public var capturedAt: Date

    public init(image: CGImage, capturedAt: Date) {
        self.image = image
        self.capturedAt = capturedAt
    }
}

public protocol WindowPixelSource: Sendable {
    func frontWindowID(for place: WindowPlace) -> UInt32?
    func latestPictureTime(for request: WindowRequest) -> Date?
    func picture(for request: WindowRequest) -> WindowPicture?
}

struct FrameFront: Equatable, Sendable {
    var windowID: UInt32
    var place: WindowPlace
    var display: CGRect
}

public final class RecentFrames: WindowPixelSource, @unchecked Sendable {
    public static let minimumSide = 32

    private struct Kept {
        var frame: ScreenFrame
        var front: FrameFront
    }

    private let lock = NSLock()
    private var kept: [UInt32: Kept] = [:]

    package let verification: BrowserReadCounts?

    public init() { verification = nil }

    package init(verification: BrowserReadCounts?) {
        self.verification = verification
    }

    public func frontWindowID(for place: WindowPlace) -> UInt32? {
        Self.uniqueFrontID(for: place, in: OnScreenWindow.all())
    }

    static func uniqueFrontID(for place: WindowPlace, in windows: [OnScreenWindow]) -> UInt32? {
        guard
            let front = FrontWindowJudge.frontWindow(
                in: windows,
                ownProcessID: ProcessInfo.processInfo.processIdentifier
            ), front.windowID != kCGNullWindowID,
            place.isSameWindow(
                asListed: WindowPlace(
                    processID: front.processID,
                    frame: front.frame,
                    title: front.title
                )
            ),
            !windows.contains(where: {
                $0.windowID != front.windowID && $0.processID == place.processID
                    && BrowserWindowAddresses.isSamePlace(place.frame, $0.frame)
            })
        else { return nil }
        return front.windowID
    }

    func keep(_ frame: ScreenFrame) {
        lock.withLock {
            guard !frame.visibility.isLocalOnly else {
                kept[frame.displayID] = nil
                return
            }
            guard let filter = frame.filter, let front = frame.front,
                !filter.mayLack(windowID: front.windowID, processID: front.place.processID),
                front.place.frame.intersects(front.display)
            else {
                if let verification {
                    if let front = frame.front, frame.filter != nil {
                        verification.record(
                            front.place.frame.intersects(front.display) ? .allFiltered : .allOutside
                        )
                    } else {
                        verification.record(.allUnstamped)
                    }
                }
                kept[frame.displayID] = nil
                return
            }
            kept[frame.displayID] = Kept(frame: frame, front: front)
        }
    }

    func forget(displayID: UInt32) {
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
        guard let (kept, rect) = match(request),
            let image = LumaCrop.image(from: kept.frame.pixelBuffer, rect: rect)
        else { return nil }
        return WindowPicture(image: image, capturedAt: kept.frame.capturedAt)
    }

    package func browserPictureTime(for request: WindowRequest) -> Date? {
        match(request, counts: verification)?.kept.frame.capturedAt
    }

    private func match(_ request: WindowRequest, counts: BrowserReadCounts? = nil) -> (
        kept: Kept, rect: CGRect
    )? {
        let all = lock.withLock { kept }
        let center = CGPoint(x: request.place.frame.midX, y: request.place.frame.midY)
        guard let entry = all.values.first(where: { $0.front.display.contains(center) }) else {
            counts?.record(.noFrame)
            return nil
        }
        guard request.windowID == entry.front.windowID,
            request.place.isSameWindow(asListed: entry.front.place)
        else {
            counts?.record(.windowMismatch)
            return nil
        }
        guard entry.frame.capturedAt > request.notBefore else {
            counts?.record(.stale)
            return nil
        }
        guard
            let rect = PixelCrop.rect(
                window: entry.front.place.frame,
                display: entry.front.display,
                pixelWidth: entry.frame.width,
                pixelHeight: entry.frame.height
            )
        else {
            counts?.record(.cropFailed)
            return nil
        }
        return (entry, rect)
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
        var bytes = Data(count: width * height)
        let copied = bytes.withUnsafeMutableBytes { destination -> Bool in
            var target = vImage_Buffer(
                data: destination.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width
            )
            return vImageCopyBuffer(&source, &target, 1, vImage_Flags(kvImageNoFlags))
                == kvImageNoError
        }
        guard copied, let provider = CGDataProvider(data: bytes as CFData) else { return nil }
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

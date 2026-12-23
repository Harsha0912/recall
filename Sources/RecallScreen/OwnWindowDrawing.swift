import AppKit
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

enum OwnWindowDrawing {
    static let redraw: Duration = .milliseconds(20)
    private static let conversion = PictureConversion()

    private struct Drawn: @unchecked Sendable {
        var image: CGImage
        var displayID: UInt32
        var background: CGColor
        var capturedAt: Date
        var drawnAt: ContinuousClock.Instant
        var pointer: CGPoint?
    }

    private struct Place: Sendable {
        var displayID: UInt32
        var width: Int
        var height: Int
    }

    static func drawn(showsCursor: Bool) -> OwnWindowCamera.Take {
        { windowID, isCurrent in
            guard await MainActor.run(body: { settled(windowID) }) != nil else { return nil }
            try? await Task.sleep(for: redraw)
            let drawn = await MainActor.run {
                draw(windowID, showsCursor: showsCursor, isCurrent: isCurrent)
            }
            guard let drawn else { return nil }
            return await conversion.run {
                pixels(of: drawn.image, on: drawn.background).map {
                    OwnWindowPicture(
                        pixelBuffer: $0,
                        displayID: drawn.displayID,
                        capturedAt: drawn.capturedAt,
                        drawnAt: drawn.drawnAt,
                        pointer: drawn.pointer
                    )
                }
            }
        }
    }

    static func captured(showsCursor: Bool) -> OwnWindowCamera.Take {
        { windowID, isCurrent in
            guard await MainActor.run(body: { settled(windowID) }) != nil else { return nil }
            try? await Task.sleep(for: redraw)
            guard let place = await MainActor.run(body: { settled(windowID) }), isCurrent(),
                let content = try? await contentOfThisProcess(),
                let window = content.windows.first(where: { $0.windowID == windowID })
            else { return nil }
            let configuration = SCStreamConfiguration()
            configuration.width = place.width
            configuration.height = place.height
            configuration.pixelFormat = PixelFormat.screen
            configuration.showsCursor = showsCursor
            configuration.ignoreShadowsSingleWindow = true
            if #available(macOS 14.2, *) { configuration.includeChildWindows = false }
            let (capturedAt, drawnAt) = (Date(), ContinuousClock.now)
            let sample = try? await SCScreenshotManager.captureSampleBuffer(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: configuration
            )
            return sample.flatMap(CMSampleBufferGetImageBuffer).map {
                OwnWindowPicture(
                    pixelBuffer: $0,
                    displayID: place.displayID,
                    capturedAt: capturedAt,
                    drawnAt: drawnAt
                )
            }
        }
    }

    private static func contentOfThisProcess() async throws -> SCShareableContent {
        guard #available(macOS 14.4, *) else { return try await SCShareableContent.everything() }
        return try await SCShareableContent.currentProcess
    }

    @MainActor
    private static func window(_ windowID: UInt32) -> NSWindow? {
        guard let window = NSApp?.window(withWindowNumber: Int(windowID)), window.isVisible,
            window.childWindows?.isEmpty ?? true, window.attachedSheet == nil
        else { return nil }
        return window
    }

    @MainActor
    private static func settled(_ windowID: UInt32) -> Place? {
        guard !Task.isCancelled, let window = window(windowID),
            let displayID = window.screen?.captureDisplayID
        else { return nil }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let scale = window.backingScaleFactor
        return Place(
            displayID: displayID,
            width: max(2, Int(window.frame.width * scale) / 2 * 2),
            height: max(2, Int(window.frame.height * scale) / 2 * 2)
        )
    }

    @MainActor
    private static func draw(_ windowID: UInt32, showsCursor: Bool, isCurrent: () -> Bool)
        -> Drawn?
    {
        let (capturedAt, drawnAt) = (Date(), ContinuousClock.now)
        var pointer: CGPoint?
        guard !Task.isCancelled, isCurrent(), let window = window(windowID),
            let displayID = window.screen?.captureDisplayID,
            let image = image(of: window, showsCursor: showsCursor, pointer: &pointer), isCurrent()
        else { return nil }
        var background = CGColor(gray: 0, alpha: 1)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor.windowBackgroundColor.cgColor
        }
        return Drawn(
            image: image,
            displayID: displayID,
            background: background,
            capturedAt: capturedAt,
            drawnAt: drawnAt,
            pointer: pointer
        )
    }

    static func pointerPlace() -> CGPoint? { CGEvent(source: nil)?.location }

    @MainActor
    static func image(of window: NSWindow, showsCursor: Bool) -> CGImage? {
        var pointer: CGPoint?
        return image(of: window, showsCursor: showsCursor, pointer: &pointer)
    }

    @MainActor
    private static func image(
        of window: NSWindow,
        showsCursor: Bool,
        pointer: inout CGPoint?
    ) -> CGImage? {
        guard let content = window.contentView else { return nil }
        let view = content.superview ?? content
        view.layoutSubtreeIfNeeded()
        guard !view.bounds.isEmpty,
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if showsCursor { pointer = drawPointer(over: window, in: bitmap) }
        return bitmap.cgImage
    }

    @MainActor
    private static func drawPointer(over window: NSWindow, in bitmap: NSBitmapImageRep) -> CGPoint?
    {
        let mouse = NSEvent.mouseLocation
        guard window.frame.contains(mouse),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let cursor = NSCursor.current
        let size = cursor.image.size
        let place = NSRect(
            x: mouse.x - window.frame.minX - cursor.hotSpot.x,
            y: mouse.y - window.frame.minY - size.height + cursor.hotSpot.y,
            width: size.width,
            height: size.height
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        cursor.image.draw(in: place)
        NSGraphicsContext.restoreGraphicsState()
        return CGPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
    }

    static func pixels(of image: CGImage, on background: CGColor) -> CVPixelBuffer? {
        let width = image.width / 2 * 2
        let height = image.height / 2 * 2
        guard width > 0, height > 0, let made = PixelBuffers.make(width: width, height: height)
        else { return nil }
        var drawn: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard
            CVPixelBufferCreate(
                nil,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attributes as CFDictionary,
                &drawn
            ) == kCVReturnSuccess, let drawn
        else { return nil }
        CVPixelBufferLockBaseAddress(drawn, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(drawn),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(drawn),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        context?.setFillColor(background)
        context?.fill(area)
        context?.draw(image, in: area)
        CVPixelBufferUnlockBaseAddress(drawn, [])
        var session: VTPixelTransferSession?
        guard context != nil,
            VTPixelTransferSessionCreate(
                allocator: nil,
                pixelTransferSessionOut: &session
            ) == noErr, let session,
            VTPixelTransferSessionTransferImage(session, from: drawn, to: made) == noErr
        else { return nil }
        return made
    }
}

final class PictureConversion: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "io.github.harsha0912.recall.own-window-picture",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var isBusy = false

    func run<Picture: Sendable>(_ convert: @escaping @Sendable () -> Picture?) async -> Picture? {
        let isFree = lock.withLock {
            defer { isBusy = true }
            return !isBusy
        }
        guard isFree else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let picture = convert()
                lock.withLock { isBusy = false }
                continuation.resume(returning: picture)
            }
        }
    }
}

extension NSScreen {
    fileprivate var captureDisplayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

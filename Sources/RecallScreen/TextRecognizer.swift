import CoreGraphics
import Foundation

public final class RecognitionCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handler: (@Sendable () -> Void)?

    public init() {}

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func cancel() {
        let run: (@Sendable () -> Void)? = lock.withLock {
            guard !cancelled else { return nil }
            cancelled = true
            defer { handler = nil }
            return handler
        }
        run?()
    }

    public func onCancel(_ action: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock {
            if cancelled { return true }
            handler = action
            return false
        }
        if runNow { action() }
    }
}

public protocol TextRecognizing: Sendable {
    func recognize(_ image: CGImage, cancel: RecognitionCancel) throws -> String
}

public struct VisionTextRecognizer: TextRecognizing {
    public init() {}

    public func recognize(_ image: CGImage, cancel: RecognitionCancel) throws -> String {
        try OCRTextReader.text(in: image, cancel: cancel)
    }
}

extension LumaThumbnail {
    public init?(image: CGImage) {
        var output = [UInt8](repeating: 0, count: Self.width * Self.height)
        let drawn = output.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress,
                    width: Self.width,
                    height: Self.height,
                    bitsPerComponent: 8,
                    bytesPerRow: Self.width,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            return true
        }
        guard drawn else { return nil }
        self.init(pixels: output)
    }
}

public struct PictureFingerprint: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var thumbnail: LumaThumbnail

    public init?(_ image: CGImage) {
        guard let thumbnail = LumaThumbnail(image: image) else { return nil }
        self.width = image.width
        self.height = image.height
        self.thumbnail = thumbnail
    }
}

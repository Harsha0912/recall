import CoreGraphics
import CoreVideo

/// Makes `420v` frames out of grey drawings, for the synthetic spike and the
/// tests, which have no real screen to capture.
///
/// Drawing straight into the brightness plane with a grey CGContext gives a
/// real-looking frame without any colour conversion. The colour plane is
/// set to neutral, so the frame is black and white.
public enum PixelBuffers {
    /// A new `420v` buffer backed by an IOSurface, like ScreenCaptureKit's.
    public static func make(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            PixelFormat.screen,
            attributes as CFDictionary,
            &buffer
        )
        return status == kCVReturnSuccess ? buffer : nil
    }

    /// A frame with `draw` painted in grey on white. In the context, (0, 0)
    /// is the bottom-left corner, as usual for Core Graphics.
    public static func make(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) -> CVPixelBuffer? {
        guard let buffer = make(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
            let context = CGContext(
                data: luma,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return nil
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        // 128 in both colour channels means "no colour".
        let chromaBytes =
            CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            * CVPixelBufferGetHeightOfPlane(buffer, 1)
        chroma.initializeMemory(as: UInt8.self, repeating: 128, count: chromaBytes)
        return buffer
    }
}

import CoreGraphics
import CoreVideo

public enum PixelBuffers {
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
        let chromaBytes =
            CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            * CVPixelBufferGetHeightOfPlane(buffer, 1)
        chroma.initializeMemory(as: UInt8.self, repeating: 128, count: chromaBytes)
        return buffer
    }
}

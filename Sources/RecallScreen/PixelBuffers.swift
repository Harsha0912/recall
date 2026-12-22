import CoreGraphics
import CoreVideo

public enum PixelBuffers {
    private static let blackLuma: ClosedRange<UInt8> = 0...19
    private static let blackChroma: ClosedRange<UInt8> = 125...131

    static func isBlack(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == PixelFormat.screen else { return false }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return isPlane(0, of: buffer, within: blackLuma, bytesPerPixel: 1)
            && isPlane(1, of: buffer, within: blackChroma, bytesPerPixel: 2)
    }

    private static func isPlane(
        _ plane: Int,
        of buffer: CVPixelBuffer,
        within range: ClosedRange<UInt8>,
        bytesPerPixel: Int
    ) -> Bool {
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(buffer, plane) * bytesPerPixel
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).allSatisfy { row in
            UnsafeRawBufferPointer(start: base + row * bytesPerRow, count: width)
                .allSatisfy(range.contains)
        }
    }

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

    public static func copy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        var made: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard
            CVPixelBufferCreate(
                nil,
                width,
                height,
                CVPixelBufferGetPixelFormatType(source),
                attributes as CFDictionary,
                &made
            ) == kCVReturnSuccess, let copy = made
        else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        let planes = CVPixelBufferIsPlanar(source) ? CVPixelBufferGetPlaneCount(source) : 0
        guard planes == (CVPixelBufferIsPlanar(copy) ? CVPixelBufferGetPlaneCount(copy) : 0)
        else { return nil }
        for plane in 0..<max(planes, 1) {
            let planar = planes > 0
            guard
                let from = planar
                    ? CVPixelBufferGetBaseAddressOfPlane(source, plane)
                    : CVPixelBufferGetBaseAddress(source),
                let to = planar
                    ? CVPixelBufferGetBaseAddressOfPlane(copy, plane)
                    : CVPixelBufferGetBaseAddress(copy)
            else { return nil }
            let fromRow =
                planar
                ? CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                : CVPixelBufferGetBytesPerRow(source)
            let toRow =
                planar
                ? CVPixelBufferGetBytesPerRowOfPlane(copy, plane)
                : CVPixelBufferGetBytesPerRow(copy)
            let rows =
                planar
                ? CVPixelBufferGetHeightOfPlane(source, plane) : CVPixelBufferGetHeight(source)
            let length = min(fromRow, toRow)
            for row in 0..<rows {
                (to + row * toRow).copyMemory(from: from + row * fromRow, byteCount: length)
            }
        }
        return copy
    }
}

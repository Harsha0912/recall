import Accelerate
import CoreVideo

public struct LumaThumbnail: Equatable, Sendable {
    public static let width = 160
    public static let height = 90

    public var pixels: [UInt8]

    public init(pixels: [UInt8]) {
        precondition(pixels.count == Self.width * Self.height)
        self.pixels = pixels
    }

    public init?(pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1,
            CVPixelBufferGetPixelFormatType(pixelBuffer) == PixelFormat.screen
        else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
            return nil
        }
        var source = vImage_Buffer(
            data: base,
            height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)),
            width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        )
        var output = [UInt8](repeating: 0, count: Self.width * Self.height)
        let error = output.withUnsafeMutableBytes { bytes in
            var destination = vImage_Buffer(
                data: bytes.baseAddress,
                height: vImagePixelCount(Self.height),
                width: vImagePixelCount(Self.width),
                rowBytes: Self.width
            )
            return vImageScale_Planar8(&source, &destination, nil, vImage_Flags(kvImageNoFlags))
        }
        guard error == kvImageNoError else { return nil }
        self.pixels = output
    }

    public func changedFraction(comparedTo other: LumaThumbnail, level: Int) -> Double {
        var changed = 0
        for index in pixels.indices
        where abs(Int(pixels[index]) - Int(other.pixels[index])) > level {
            changed += 1
        }
        return Double(changed) / Double(pixels.count)
    }
}

public enum PixelFormat {
    public static let screen = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
}

import Accelerate
import CoreVideo

/// A tiny grey copy of a frame, used to tell whether the screen changed.
///
/// Comparing two 160 x 90 pictures costs almost nothing, while comparing two
/// full 5K frames would cost more than encoding them. Each thumbnail pixel
/// is the average brightness of one block of the real frame, so a changed
/// word moves its block's value even when no single sample point lands on it.
public struct LumaThumbnail: Equatable, Sendable {
    public static let width = 160
    public static let height = 90

    /// Brightness from 0 to 255, row by row.
    public var pixels: [UInt8]

    public init(pixels: [UInt8]) {
        precondition(pixels.count == Self.width * Self.height)
        self.pixels = pixels
    }

    /// Shrinks the brightness plane of a `420v` frame. Returns nil for any
    /// other pixel format.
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

    /// The share of thumbnail pixels whose brightness moved by more than
    /// `level` steps, from 0 (same picture) to 1 (every block changed).
    public func changedFraction(comparedTo other: LumaThumbnail, level: Int) -> Double {
        var changed = 0
        for index in pixels.indices
        where abs(Int(pixels[index]) - Int(other.pixels[index])) > level {
            changed += 1
        }
        return Double(changed) / Double(pixels.count)
    }
}

/// The pixel format every frame source delivers.
public enum PixelFormat {
    /// `420v`: 8-bit YUV with a full-size brightness plane and a half-size
    /// colour plane. The HEVC encoder takes it without a conversion step.
    public static let screen = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
}

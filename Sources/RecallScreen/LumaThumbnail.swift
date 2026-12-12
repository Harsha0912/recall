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
        if sameBytes(as: other) {
            return 0
        }
        let changed = pixels.withUnsafeBufferPointer { mine in
            other.pixels.withUnsafeBufferPointer { theirs in
                var count = 0
                for index in 0..<min(mine.count, theirs.count) {
                    let difference = Int(mine[index]) - Int(theirs[index])
                    if difference > level || difference < -level {
                        count += 1
                    }
                }
                return count
            }
        }
        return Double(changed) / Double(pixels.count)
    }

    private func sameBytes(as other: LumaThumbnail) -> Bool {
        guard pixels.count == other.pixels.count else { return false }
        return pixels.withUnsafeBytes { mine in
            other.pixels.withUnsafeBytes { theirs in
                guard let left = mine.baseAddress, let right = theirs.baseAddress else {
                    return true
                }
                return memcmp(left, right, mine.count) == 0
            }
        }
    }
}

public enum PixelFormat {
    public static let screen = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
}

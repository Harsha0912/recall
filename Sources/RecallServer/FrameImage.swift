import CoreGraphics
import Foundation
import ImageIO
import RecallStorage
import UniformTypeIdentifiers

/// One frame of the visual record as JPEG bytes, made in memory and never
/// written to disk.
public struct FrameImage: Sendable {
    /// High enough that small text stays readable, a fraction of PNG's size.
    static let quality = 0.85

    public var frame: FrameRecord
    public var jpeg: Data

    /// The HTTP answer. Two headers say which frame it is, so a caller that
    /// asked by time knows exactly which one came back.
    var response: HTTPResponse {
        HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": "image/jpeg",
                "X-Recall-Frame-Id": "\(frame.id ?? 0)",
                "X-Recall-Captured-At": ISO8601DateFormatter().string(from: frame.capturedAt),
            ],
            body: jpeg
        )
    }

    /// `image` as JPEG bytes, or nil if ImageIO cannot encode it.
    static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

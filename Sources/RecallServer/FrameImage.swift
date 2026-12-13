import CoreGraphics
import Foundation
import ImageIO
import RecallStorage
import UniformTypeIdentifiers

public struct FrameImage: Sendable {
    static let quality = 0.85

    public var frame: FrameRecord
    public var jpeg: Data

    var response: HTTPResponse {
        HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": "image/jpeg",
                "X-Recall-Frame-Id": "\(frame.id ?? 0)",
                "X-Recall-Display-Id": "\(frame.displayID)",
                "X-Recall-Captured-At": ISO8601DateFormatter().string(from: frame.capturedAt),
            ],
            body: jpeg
        )
    }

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

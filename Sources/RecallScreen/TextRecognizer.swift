import CoreGraphics
import Foundation
import Vision

public protocol TextRecognizing: Sendable {
    func recognize(_ image: CGImage) throws -> String
}

public struct VisionTextRecognizer: TextRecognizing {
    public enum Level: String, Sendable {
        case fast, accurate
    }

    public var level: Level
    public var usesLanguageCorrection: Bool

    public init(level: Level = .accurate, usesLanguageCorrection: Bool = false) {
        self.level = level
        self.usesLanguageCorrection = usesLanguageCorrection
    }

    public func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .fast ? .fast : .accurate
        request.usesLanguageCorrection = usesLanguageCorrection
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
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

    public func looksLike(_ other: PictureFingerprint) -> Bool {
        width == other.width && height == other.height
            && thumbnail.changedFraction(
                comparedTo: other.thumbnail,
                level: FrameKeeper.defaultChangeLevel
            ) == 0
    }
}

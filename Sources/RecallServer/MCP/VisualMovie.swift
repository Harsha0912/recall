import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import RecallScreen
import UniformTypeIdentifiers

final class VisualMovie: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let data: Data

    init(data: Data) { self.data = data }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let read = request.dataRequest {
            let offset = read.currentOffset > 0 ? read.currentOffset : read.requestedOffset
            guard offset >= 0, offset <= Int64(data.count) else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            let wanted = read.requestedOffset.addingReportingOverflow(
                Int64(read.requestedLength)
            )
            let end =
                read.requestsAllDataToEndOfResource || wanted.overflow
                ? data.count : Int(min(Int64(data.count), max(offset, wanted.partialValue)))
            read.respond(with: data.subdata(in: Int(offset)..<end))
        }
        request.finishLoading()
        return true
    }

    func image(milliseconds: Int, elapsed: TimeInterval) async throws -> CGImage {
        guard let url = URL(string: "recall-memory://visual/movie.mp4") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "recall.visual.memory"))
        let image = try await ExactFrameImage.image(
            in: asset,
            milliseconds: milliseconds,
            elapsed: elapsed,
            preview: true
        )
        return withExtendedLifetime(self) { image }
    }
}

enum VisualJPEG {
    struct Encoded: Equatable, Sendable {
        let data: Data
        let width: Int
        let height: Int
    }

    static let mimeType = "image/jpeg"
    static let byteLimit = 196_608
    static let steps: [(edge: Int, quality: Double)] = [(768, 0.6), (512, 0.5)]

    static func encode(_ image: CGImage, byteLimit: Int = byteLimit) -> Encoded? {
        for step in steps {
            guard let encoded = encode(image, edge: step.edge, quality: step.quality) else {
                return nil
            }
            if encoded.data.count <= byteLimit { return encoded }
        }
        return nil
    }

    private static func encode(_ image: CGImage, edge: Int, quality: Double) -> Encoded? {
        let longest = max(image.width, image.height)
        guard longest > 0 else { return nil }
        let scale = min(1, Double(edge) / Double(longest))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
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
        CGImageDestinationAddImage(destination, scaled, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Encoded(data: data as Data, width: width, height: height)
    }
}

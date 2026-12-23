import AVFoundation
import Foundation
import UniformTypeIdentifiers

package enum MemoryMovieFrame {
    package static func image(
        movie: Data,
        offsetMilliseconds: Int,
        elapsed: TimeInterval,
        preview: Bool = false
    ) async throws -> CGImage {
        try Task.checkCancellation()
        let loader = MemoryMovieLoader(data: movie)
        guard let url = URL(string: "recall-memory://local/\(UUID().uuidString).mp4") else {
            throw FrameReaderError.unverifiedFrame
        }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let image = try await ExactFrameImage.image(
            in: asset,
            milliseconds: offsetMilliseconds,
            elapsed: elapsed,
            preview: preview
        )
        return withExtendedLifetime(loader) { image }
    }

    package static func bytes(
        from requested: Int64,
        current: Int64,
        length: Int,
        toEnd: Bool,
        of size: Int
    ) -> Range<Int>? {
        let start = current > 0 ? current : requested
        guard start >= 0, start <= Int64(size) else { return nil }
        let (end, overflow) = requested.addingReportingOverflow(Int64(length))
        guard !toEnd, !overflow else { return Int(start)..<size }
        return Int(start)..<Int(min(Int64(size), max(start, end)))
    }
}

final class MemoryMovieLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let data: Data
    let queue = DispatchQueue(label: "recall.memory.movie")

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
            guard
                let bytes = MemoryMovieFrame.bytes(
                    from: read.requestedOffset,
                    current: read.currentOffset,
                    length: read.requestedLength,
                    toEnd: read.requestsAllDataToEndOfResource,
                    of: data.count
                )
            else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            read.respond(with: data.subdata(in: bytes))
        }
        request.finishLoading()
        return true
    }
}

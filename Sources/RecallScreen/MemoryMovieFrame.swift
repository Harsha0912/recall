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
            let offset = read.currentOffset > 0 ? read.currentOffset : read.requestedOffset
            guard offset >= 0, offset <= Int64(data.count) else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            let requestedEnd = read.requestedOffset + Int64(read.requestedLength)
            let end =
                read.requestsAllDataToEndOfResource
                ? data.count : Int(min(Int64(data.count), max(offset, requestedEnd)))
            read.respond(with: data.subdata(in: Int(offset)..<end))
        }
        request.finishLoading()
        return true
    }
}

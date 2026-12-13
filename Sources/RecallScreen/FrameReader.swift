import AVFoundation
import ImageIO
import RecallStorage
import UniformTypeIdentifiers

public struct FrameReader: Sendable {
    private let database: RecallDatabase
    private let files: EncryptedFileStore
    private let cache: DecryptedSegmentCache?

    public init(
        database: RecallDatabase,
        files: EncryptedFileStore,
        cache: DecryptedSegmentCache? = nil
    ) {
        self.database = database
        self.files = files
        self.cache = cache
    }

    public func frame(nearest date: Date, displayID: UInt32? = nil) throws -> FrameRecord? {
        try database.video.frame(nearest: date, displayID: displayID)
    }

    public func image(of frame: FrameRecord) async throws -> CGImage {
        guard let segment = try database.video.segment(id: frame.videoSegmentID) else {
            throw FrameReaderError.segmentMissing(frame.videoSegmentID)
        }
        guard segment.displayID == frame.displayID else {
            throw FrameReaderError.displayMismatch
        }
        guard let cache else {
            let plainURL = try files.decryptToTemporaryFile(segment.file)
            defer { try? FileManager.default.removeItem(at: plainURL) }
            return try await Self.image(at: frame.offsetMilliseconds, in: plainURL)
        }
        let lease = await cache.acquire(segment.file, from: files)
        do {
            let plainURL = try await lease.plaintext.value
            let image = try await Self.image(at: frame.offsetMilliseconds, in: plainURL)
            await cache.release(lease, failed: false)
            return image
        } catch {
            await cache.release(lease, failed: true)
            throw error
        }
    }

    private static func image(at milliseconds: Int, in plainURL: URL) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: plainURL))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(value: CMTimeValue(milliseconds), timescale: 1_000)
        return try await generator.image(at: time).image
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else {
            throw FrameReaderError.couldNotWrite(url.path)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw FrameReaderError.couldNotWrite(url.path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum FrameReaderError: Error, Equatable, CustomStringConvertible {
    case segmentMissing(Int64)
    case displayMismatch
    case couldNotWrite(String)

    public var description: String {
        switch self {
        case .segmentMissing(let id): "video segment \(id) is missing"
        case .displayMismatch: "frame and video segment belong to different displays"
        case .couldNotWrite(let path): "could not write \(path)"
        }
    }
}

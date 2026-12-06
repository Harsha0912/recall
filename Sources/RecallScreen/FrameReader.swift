import AVFoundation
import ImageIO
import RecallStorage
import UniformTypeIdentifiers

public struct FrameReader: Sendable {
    private let database: RecallDatabase
    private let files: EncryptedFileStore

    public init(database: RecallDatabase, files: EncryptedFileStore) {
        self.database = database
        self.files = files
    }

    public func frame(nearest date: Date, displayID: UInt32? = nil) throws -> FrameRecord? {
        try database.video.frame(nearest: date, displayID: displayID)
    }

    public func image(of frame: FrameRecord) async throws -> CGImage {
        guard let segment = try database.video.segment(id: frame.videoSegmentID) else {
            throw FrameReaderError.segmentMissing(frame.videoSegmentID)
        }
        let plainURL = try files.decryptToTemporaryFile(segment.file)
        defer { try? FileManager.default.removeItem(at: plainURL) }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: plainURL))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(value: CMTimeValue(frame.offsetMilliseconds), timescale: 1_000)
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
    case couldNotWrite(String)

    public var description: String {
        switch self {
        case .segmentMissing(let id): "video segment \(id) is missing"
        case .couldNotWrite(let path): "could not write \(path)"
        }
    }
}

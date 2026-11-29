import AVFoundation
import ImageIO
import RecallStorage
import UniformTypeIdentifiers

/// Shows one past frame: finds its segment, decrypts the segment to a
/// temporary file, and pulls the picture out with AVAssetImageGenerator.
///
/// A search hit has a time. `frame(nearest:)` turns that time into the
/// closest kept frame, and `image(of:)` gives its picture.
public struct FrameReader: Sendable {
    private let database: RecallDatabase
    private let files: EncryptedFileStore

    public init(database: RecallDatabase, files: EncryptedFileStore) {
        self.database = database
        self.files = files
    }

    /// The kept frame closest to `date`. Nil when there is no video.
    public func frame(nearest date: Date, displayID: UInt32? = nil) throws -> FrameRecord? {
        try database.video.frame(nearest: date, displayID: displayID)
    }

    /// The picture of `frame`, at its full recorded size.
    ///
    /// The decrypted segment exists only while this runs: it is a 0600 file
    /// in a 0700 temporary folder, deleted before this returns.
    public func image(of frame: FrameRecord) async throws -> CGImage {
        guard let segment = try database.video.segment(id: frame.videoSegmentID) else {
            throw FrameReaderError.segmentMissing(frame.videoSegmentID)
        }
        let plainURL = try files.decryptToTemporaryFile(segment.file)
        defer { try? FileManager.default.removeItem(at: plainURL) }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: plainURL))
        // Exactly the stored frame, not the nearest key frame.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(value: CMTimeValue(frame.offsetMilliseconds), timescale: 1_000)
        return try await generator.image(at: time).image
    }

    /// Saves `image` as a PNG at `url`, readable by this user only.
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
    /// The frame row points at a segment that is gone.
    case segmentMissing(Int64)
    case couldNotWrite(String)

    public var description: String {
        switch self {
        case .segmentMissing(let id): "video segment \(id) is missing"
        case .couldNotWrite(let path): "could not write \(path)"
        }
    }
}

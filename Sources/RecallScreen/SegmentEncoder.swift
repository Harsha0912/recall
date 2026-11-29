import AVFoundation
import UniformTypeIdentifiers

/// Encodes the kept frames of one video segment with the hardware HEVC
/// encoder, into memory instead of a file.
///
/// AVAssetWriter hands the finished MP4 pieces to a delegate instead of
/// writing them to disk (a fragmented MP4, the format HLS streaming uses).
/// So the plain video never touches the disk: `finish` returns the bytes and
/// `SegmentSaver` encrypts them straight into the media folder. The cost is
/// that a crash loses the open segment, up to five minutes of video.
///
/// Frames are sparse (only changed ones, at most a few a second), so each
/// one gets its own time stamp and lasts until the next.
final class SegmentEncoder {
    let width: Int
    let height: Int

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let collector = PieceCollector()
    private var lastOffset: CMTime?

    /// 0 is the smallest file, 1 is lossless. 0.6 keeps small text sharp;
    /// DECISIONS.md has the bytes per frame we measured.
    static let quality = 0.6
    /// A key frame at least every 30 seconds, so showing one frame never
    /// decodes more than 30 seconds of changes.
    static let keyFrameInterval = 30.0

    init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        writer = AVAssetWriter(contentType: UTType.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        // Hand over pieces once a minute; we join them at the end anyway.
        writer.preferredOutputSegmentInterval = CMTime(seconds: 60, preferredTimescale: 1_000)
        writer.initialSegmentStartTime = .zero
        writer.delegate = collector

        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoQualityKey: Self.quality,
                    AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
                    AVVideoAllowFrameReorderingKey: false,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: nil
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? SegmentEncoderError.couldNotStart
        }
        writer.startSession(atSourceTime: .zero)
    }

    /// Adds one frame, `offset` seconds after the segment started. Returns
    /// false when the frame was dropped: its time is not after the last
    /// frame's, or the encoder stayed busy with earlier frames for a second.
    @discardableResult
    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        let time = CMTime(seconds: offset, preferredTimescale: 1_000)
        if let lastOffset, time <= lastOffset {
            return false
        }
        // At one frame a second the encoder is nearly always ready. When it
        // is not, wait a little instead of losing the frame.
        for _ in 0..<200 where !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard input.isReadyForMoreMediaData else { return false }
        guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
            throw writer.error ?? SegmentEncoderError.appendFailed
        }
        lastOffset = time
        return true
    }

    /// Finishes the segment, `offset` seconds after it started, and returns
    /// the whole MP4. The last frame lasts until `offset`.
    func finish(at offset: TimeInterval) async throws -> Data {
        input.markAsFinished()
        let end = CMTime(seconds: offset, preferredTimescale: 1_000)
        writer.endSession(atSourceTime: max(end, lastOffset ?? .zero))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? SegmentEncoderError.finishFailed
        }
        return collector.joined()
    }

    /// Throws away the segment, for pause.
    func cancel() {
        writer.cancelWriting()
    }
}

enum SegmentEncoderError: Error {
    case couldNotStart
    case appendFailed
    case finishFailed
}

/// Collects the MP4 pieces AVAssetWriter hands over. They arrive on the
/// writer's own queue, so a lock guards the buffer.
private final class PieceCollector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func assetWriter(
        _ writer: AVAssetWriter,
        didOutputSegmentData segmentData: Data,
        segmentType: AVAssetSegmentType,
        segmentReport: AVAssetSegmentReport?
    ) {
        lock.lock()
        defer { lock.unlock() }
        data.append(segmentData)
    }

    func joined() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

import AVFoundation
import UniformTypeIdentifiers

final class SegmentEncoder {
    let width: Int
    let height: Int

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let collector = PieceCollector()
    private var lastOffset: CMTime?

    private static let timeScale: CMTimeScale = 1_000

    static func presentationTime(_ offset: TimeInterval) -> CMTime {
        let ticks = (offset * Double(timeScale)).rounded()
        guard let value = CMTimeValue(exactly: ticks) else { return .invalid }
        return CMTime(value: value, timescale: timeScale)
    }

    static let quality = 0.6
    static let keyFrameInterval = 30.0
    static let steadyKeyFrameInterval = 60

    init(width: Int, height: Int, steady: Bool = false) throws {
        self.width = width
        self.height = height
        writer = AVAssetWriter(contentType: UTType.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = Self.presentationTime(60)
        writer.initialSegmentStartTime = .zero
        writer.delegate = collector

        var compression: [String: Any] = [
            AVVideoQualityKey: Self.quality,
            AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if steady {
            compression[AVVideoMaxKeyFrameIntervalKey] = Self.steadyKeyFrameInterval
            compression[AVVideoMaxKeyFrameIntervalDurationKey] = Double(Self.steadyKeyFrameInterval)
        }
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression,
            ]
        )
        input.mediaTimeScale = Self.timeScale
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: nil
        )
        guard writer.canAdd(input) else { throw SegmentEncoderError.couldNotStart }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? SegmentEncoderError.couldNotStart
        }
        writer.startSession(atSourceTime: .zero)
    }

    @discardableResult
    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        let time = Self.presentationTime(offset)
        guard time.isValid else { return false }
        if let lastOffset, time <= lastOffset {
            return false
        }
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

    func finish(at offset: TimeInterval) async throws -> Data {
        let end = Self.presentationTime(offset)
        guard end.isValid else { throw SegmentEncoderError.finishFailed }
        guard writer.status == .writing else {
            throw writer.error ?? SegmentEncoderError.finishFailed
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: max(end, lastOffset ?? .zero))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? SegmentEncoderError.finishFailed
        }
        return collector.joined()
    }

    func cancel() {
        writer.cancelWriting()
    }
}

enum SegmentEncoderError: Error {
    case couldNotStart
    case appendFailed
    case finishFailed
}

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

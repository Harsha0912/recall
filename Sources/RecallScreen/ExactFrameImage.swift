import AVFoundation
import RecallStorage

actor FrameSampleWorker {
    static let shared = FrameSampleWorker()
    nonisolated let queue = DispatchSerialQueue(label: "recall.frame.verify")

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    func read<Value>(_ input: sending Value, _ operation: @Sendable (Value) throws -> Void)
        throws -> sending Value
    {
        try Task.checkCancellation()
        try operation(input)
        try Task.checkCancellation()
        return input
    }
}

package enum ExactFrameImage {
    package static func validate(
        _ frame: FrameRecord,
        segment: VideoSegment,
        database: RecallDatabase
    )
        throws
    {
        guard frame.displayID == segment.displayID else { throw FrameReaderError.displayMismatch }
        guard frame.id != nil, frame.videoSegmentID == segment.id,
            frame.capturedAt >= segment.startedAt, frame.capturedAt < segment.endedAt,
            frame.offsetMilliseconds >= 0,
            try database.video.isUniqueFrame(frame)
        else { throw FrameReaderError.unverifiedFrame }
    }

    package static func image(
        in asset: sending AVURLAsset,
        milliseconds: Int,
        elapsed: TimeInterval,
        preview: Bool = false
    ) async throws -> CGImage {
        try Task.checkCancellation()
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else {
            throw FrameReaderError.unverifiedFrame
        }
        let scale = try await track.load(.naturalTimeScale)
        let time = try position(milliseconds: milliseconds, elapsed: elapsed, scale: scale)
        let verified = try await FrameSampleWorker.shared.read((asset, track)) { source in
            try verifySample(at: time, asset: source.0, track: source.1)
        }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: verified.0)
        if preview {
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1440, height: 900)
        }
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at: time)
        try Task.checkCancellation()
        guard CMTimeCompare(result.actualTime, time) == 0 else {
            throw FrameReaderError.unverifiedFrame
        }
        return result.image
    }

    static func position(milliseconds: Int, elapsed: TimeInterval, scale: CMTimeScale) throws
        -> CMTime
    {
        let delta = elapsed * 1000 - Double(milliseconds)
        guard milliseconds >= 0, milliseconds <= Int.max / 1000, elapsed >= 0,
            delta.isFinite
        else { throw FrameReaderError.unverifiedFrame }
        let stored = CMTime(value: Int64(milliseconds), timescale: 1000)
        switch scale {
        case 600:
            guard delta >= -0.001, delta < 1.001 else { throw FrameReaderError.unverifiedFrame }
            return stored.convertScale(scale, method: .roundHalfAwayFromZero)
        case 1000:
            guard abs(delta) <= 0.501 else { throw FrameReaderError.unverifiedFrame }
            return stored
        default:
            throw FrameReaderError.unverifiedFrame
        }
    }

    private static func verifySample(at time: CMTime, asset: AVURLAsset, track: AVAssetTrack) throws
    {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw FrameReaderError.unverifiedFrame }
        reader.add(output)
        let tick = CMTime(value: 1, timescale: time.timescale)
        let lower = max(CMTime.zero, time - tick)
        let upper = time + tick
        reader.timeRange = CMTimeRange(start: lower, end: upper + tick)
        try Task.checkCancellation()
        guard reader.startReading() else { throw FrameReaderError.unverifiedFrame }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }
        var found = false
        var inspected = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            inspected += 1
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard inspected <= 192 else { throw FrameReaderError.unverifiedFrame }
            let count = CMSampleBufferGetNumSamples(sample)
            if count == 0 { continue }
            guard pts.isNumeric, count == 1 else {
                throw FrameReaderError.unverifiedFrame
            }
            guard pts >= lower, pts <= upper else { continue }
            guard !found, CMTimeCompare(pts, time) == 0 else {
                throw FrameReaderError.unverifiedFrame
            }
            found = true
        }
        guard found, reader.status == .completed else { throw FrameReaderError.unverifiedFrame }
    }
}

import CoreVideo
import Foundation

/// What an `OpenSegment` needs from a video encoder. `SegmentEncoder` is the
/// real one (hardware HEVC). Tests pass a fake, so the frame path is tested
/// without encoding any video.
protocol VideoSegmentEncoder: AnyObject {
    var width: Int { get }
    var height: Int { get }

    /// Adds one frame, `offset` seconds after the segment started. Returns
    /// false when the frame was dropped.
    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool

    /// Finishes the segment and returns the whole MP4.
    func finish(at offset: TimeInterval) async throws -> Data

    /// Throws the segment away. Never called while `append` or `finish`
    /// runs; `OpenSegment` waits for them first.
    func cancel()
}

extension SegmentEncoder: VideoSegmentEncoder {}

/// Makes the encoder for a new segment of this width and height.
typealias MakeVideoEncoder =
    @Sendable (_ width: Int, _ height: Int) throws -> any VideoSegmentEncoder

/// The real encoder.
let makeHEVCEncoder: MakeVideoEncoder = { width, height in
    try SegmentEncoder(width: width, height: height)
}

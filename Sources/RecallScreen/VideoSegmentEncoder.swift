import CoreVideo
import Foundation

protocol VideoSegmentEncoder: AnyObject {
    var width: Int { get }
    var height: Int { get }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool

    func finish(at offset: TimeInterval) async throws -> Data

    func cancel()
}

extension SegmentEncoder: VideoSegmentEncoder {}

typealias MakeVideoEncoder =
    @Sendable (_ width: Int, _ height: Int) throws -> any VideoSegmentEncoder

let makeHEVCEncoder: MakeVideoEncoder = { width, height in
    try SegmentEncoder(width: width, height: height)
}

let makeSteadyHEVCEncoder: MakeVideoEncoder = { width, height in
    try SegmentEncoder(width: width, height: height, steady: true)
}

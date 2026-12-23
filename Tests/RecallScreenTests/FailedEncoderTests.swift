import Foundation
import Testing

@testable import RecallScreen

@Test func finishingAVideoWhoseWriterStoppedReportsAnError() async throws {
    let frame = squareFrame(x: 0, at: 0)
    let encoder = try SegmentEncoder(width: frame.width, height: frame.height)
    #expect(try await encoder.append(frame.pixelBuffer, at: 0))
    encoder.cancel()
    var failure: (any Error)?
    do {
        _ = try await encoder.finish(at: 1)
    } catch {
        failure = error
    }
    #expect(failure is SegmentEncoderError)
}

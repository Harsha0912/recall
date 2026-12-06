import Foundation
import RecallCore

public struct TranscriptSegment: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public protocol TranscriptionEngine: Sendable {
    var tier: HardwareTier { get }

    func prepare() async throws

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment]
}

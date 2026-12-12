import Foundation

public enum SpeechVerdict: Equatable, Sendable {
    case speech
    case noSpeech
    case unknown
}

public protocol SpeechCheck: Sendable {
    func verdict(on samples: [Float]) async -> SpeechVerdict
}

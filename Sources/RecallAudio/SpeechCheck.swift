import Foundation

public enum SpeechVerdict: Equatable, Sendable {
    case speech
    case noSpeech
    case unknown
}

public protocol SpeechCheck: Sendable {
    func verdict(on samples: [Float]) async -> SpeechVerdict

    var windowSamples: Int { get }
}

extension SpeechCheck {
    public var windowSamples: Int { 1 }
}

enum SpeechOutcome: Sendable, Equatable {
    case speech
    case noSpeech
    case unavailable
    case failed

    var verdict: SpeechVerdict {
        switch self {
        case .speech: .speech
        case .noSpeech: .noSpeech
        case .unavailable, .failed: .unknown
        }
    }
}

protocol DetailedSpeechCheck: SpeechCheck {
    func outcome(on samples: [Float]) async -> SpeechOutcome
}

import Foundation
import RecallCore
import Vision

public enum OCRCostProbe {
    public enum Level: String, CaseIterable, Sendable {
        case fast, accurate
    }

    public struct Result: Sendable {
        public var milliseconds: [Double]
        public var linesFound: Int
        public var linesToBlur: Int
    }

    public static func measure(
        frames: [ScreenFrame],
        level: Level
    ) throws -> Result {
        let redactor = Redactor()
        var result = Result(milliseconds: [], linesFound: 0, linesToBlur: 0)
        for frame in frames {
            let started = Date()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level == .fast ? .fast : .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cvPixelBuffer: frame.pixelBuffer).perform([request])
            for observation in request.results ?? [] {
                guard let text = observation.topCandidates(1).first?.string else { continue }
                result.linesFound += 1
                if redactor.redact(text) != text {
                    result.linesToBlur += 1
                }
            }
            result.milliseconds.append(Date().timeIntervalSince(started) * 1_000)
        }
        return result
    }
}

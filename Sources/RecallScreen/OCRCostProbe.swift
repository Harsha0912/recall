import Foundation
import RecallCore
import Vision

/// Measures what it would cost to blur secrets in the video: run Vision's
/// text recognition on a kept frame and check each line with `Redactor`.
///
/// This only measures. Recall does not blur frames; DECISIONS.md has the
/// numbers and the reason.
public enum OCRCostProbe {
    /// Vision's two speeds: `fast` reads less well, `accurate` costs more.
    public enum Level: String, CaseIterable, Sendable {
        case fast, accurate
    }

    public struct Result: Sendable {
        public var milliseconds: [Double]
        public var linesFound: Int
        /// Lines the redactor would mask, so their boxes would be blurred.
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

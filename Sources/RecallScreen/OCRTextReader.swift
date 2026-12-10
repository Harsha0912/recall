import CoreGraphics
import Vision

/// Reads the text in a screenshot with Vision. This is the fallback for apps
/// that do not expose their text to the accessibility API.
public enum OCRTextReader {
    /// Returns the lines Vision finds, top to bottom, joined with newlines.
    /// An image with no text gives an empty string.
    public static func text(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Vision puts the origin at the bottom left, so the top line has the
        // largest maxY.
        return (request.results ?? [])
            .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}

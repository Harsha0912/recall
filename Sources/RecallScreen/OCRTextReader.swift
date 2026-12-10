import CoreGraphics
import Vision

/// Reads the text in a screenshot with Vision. This is the fallback for apps
/// that do not expose their text to the accessibility API.
public enum OCRTextReader {
    /// Returns the rows of text Vision finds, top to bottom, joined with
    /// newlines. Pieces on one row, such as a label and its value, are read
    /// left to right and joined with a space. An image with no text, or too
    /// small to hold any, gives an empty string.
    public static func text(in image: CGImage) throws -> String {
        // Vision throws on an image 2 pixels or less on a side, and no text
        // fits in one anyway.
        guard image.width > 2, image.height > 2 else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Vision puts the origin at the bottom left, so the top line has the
        // largest maxY.
        let lines = (request.results ?? []).sorted {
            $0.boundingBox.maxY > $1.boundingBox.maxY
        }
        var rows: [[VNRecognizedTextObservation]] = []
        for line in lines {
            if let first = rows.last?.first, sameRow(line.boundingBox, first.boundingBox) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
        }
        .joined(separator: "\n")
    }

    /// Two lines share a row when the middle of each is inside the other. A
    /// tall box, such as a misread column, then does not swallow its
    /// neighbours.
    private static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minY <= b.midY && b.midY <= a.maxY && b.minY <= a.midY && a.midY <= b.maxY
    }
}

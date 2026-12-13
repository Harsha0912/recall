import CoreGraphics
import Vision

public enum OCRTextReader {
    public static func text(in image: CGImage, cancel: RecognitionCancel? = nil) throws -> String {
        guard image.width > 2, image.height > 2 else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        nonisolated(unsafe) let running = request
        cancel?.onCancel { running.cancel() }
        guard cancel?.isCancelled != true else { throw CancellationError() }
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard cancel?.isCancelled != true else { throw CancellationError() }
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

    private static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minY <= b.midY && b.midY <= a.maxY && b.minY <= a.midY && a.midY <= b.maxY
    }
}

import AppKit
import Vision

guard let image = NSImage(contentsOfFile: CommandLine.arguments[1]),
    let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else { exit(1) }
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
try VNImageRequestHandler(cgImage: picture).perform([request])
for item in request.results ?? [] {
    guard let text = item.topCandidates(1).first?.string else { continue }
    let box = item.boundingBox
    print(
        String(format: "%.4f %.4f ", box.midX, 1 - box.midY) + text.replacing("\n", with: " ")
    )
}

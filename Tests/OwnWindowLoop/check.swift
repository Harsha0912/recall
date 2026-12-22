import AppKit
import Vision

struct Plan: Decodable {
    struct Truth: Decodable {
        var name: String
        var cursorPicture: String
        var plainPicture: String?
        var panel: [Double]?
        var pointer: [Double]?
    }
    struct Shot: Decodable {
        var id: String
        var path: String
        var truths: [String]
    }
    var width: Int
    var height: Int
    var area: [Double]
    var truths: [Truth]
    var shots: [Shot]
}

let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))

func image(_ path: String) -> CGImage? {
    NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
}
func gray(_ image: CGImage, onto panel: [Double]? = nil) -> [UInt8] {
    let place = panel.map {
        CGRect(x: $0[0], y: Double(plan.height) - $0[1] - $0[3], width: $0[2], height: $0[3])
    } ?? CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
    let count = plan.width * plan.height
    let context = CGContext(
        data: nil, width: plan.width, height: plan.height, bitsPerComponent: 8, bytesPerRow: plan.width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    )
    context?.interpolationQuality = .high
    context?.draw(image, in: place)
    guard let bytes = context?.data else { return [UInt8](repeating: 0, count: count) }
    return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: count))
}
func difference(_ one: [UInt8], _ two: [UInt8], _ box: [Double]) -> Double {
    let left = max(0, Int(box[0])), top = max(0, Int(box[1]))
    let right = min(plan.width, Int(box[0] + box[2])), bottom = min(plan.height, Int(box[1] + box[3]))
    guard right > left, bottom > top else { return -1 }
    var total = 0
    for y in top..<bottom {
        for x in left..<right { total += abs(Int(one[y * plan.width + x]) - Int(two[y * plan.width + x])) }
    }
    return (Double(total) / Double((right - left) * (bottom - top)) * 100).rounded() / 100
}
func read(_ image: CGImage, _ box: [Double]) -> [String] {
    let across = Double(image.width) / Double(plan.width), down = Double(image.height) / Double(plan.height)
    let part = CGRect(x: box[0] * across, y: box[1] * down, width: box[2] * across, height: box[3] * down)
    guard let cut = image.cropping(to: part) else { return [] }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: cut).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

var truths: [String: (cursor: [UInt8], plain: [UInt8]?, panel: [Double]?, pointer: [Double]?)] = [:]
var readings: [String: Any] = [:]
for truth in plan.truths {
    guard let picture = image(truth.cursorPicture) else { continue }
    truths[truth.name] = (gray(picture), truth.plainPicture.flatMap(image).map { gray($0) }, truth.panel, truth.pointer)
    readings[truth.name] = read(picture, truth.panel ?? plan.area)
}
var rows: [String: Any] = [:]
for shot in plan.shots {
    autoreleasepool {
        guard let picture = image(shot.path) else { return }
        let shape = Double(picture.width) / Double(picture.height)
        let whole = Double(plan.width) / Double(plan.height), only = plan.area[2] / plan.area[3]
        let windowOnly = abs(shape - only) < abs(shape - whole)
        let pixels = gray(picture, onto: windowOnly ? plan.area : nil)
        let ordered = pixels.sorted()
        var row: [String: Any] = [
            "size": [picture.width, picture.height],
            "average": ordered.reduce(0) { $0 + Int($1) } / ordered.count,
            "bright": Int(ordered[ordered.count * 99 / 100]),
            "windowOnly": windowOnly,
            "text": read(picture, windowOnly ? [0, 0, Double(plan.width), Double(plan.height)] : plan.area),
        ]
        var away: [String: Double] = [:]
        var cursor: [String: [Double]] = [:]
        for name in shot.truths {
            guard let truth = truths[name] else { continue }
            away[name] = difference(pixels, truth.cursor, plan.area)
            if let point = truth.pointer, let plain = truth.plain {
                let box = [point[0] - 4, point[1] - 4, 20, 24]
                cursor[name] = [
                    difference(pixels, truth.cursor, box), difference(pixels, plain, box),
                    difference(truth.cursor, plain, box),
                ]
            }
        }
        row["away"] = away
        row["cursor"] = cursor
        rows[shot.id] = row
    }
}
let result: [String: Any] = ["truths": readings, "shots": rows]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]))

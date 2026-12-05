import CoreGraphics
import Darwin
import Foundation
import RecallScreen

enum OCRBench {
    struct Size {
        var name: String
        var points: CGSize
    }

    static let sizes = [
        Size(name: "800x600 pt", points: CGSize(width: 800, height: 600)),
        Size(name: "1280x800 pt", points: CGSize(width: 1_280, height: 800)),
        Size(name: "1728x1080 pt", points: CGSize(width: 1_728, height: 1_080)),
    ]

    static func run(spec: String) throws {
        let parts = spec.split(separator: ",").map(String.init)
        guard parts.count == 3, let level = VisionTextRecognizer.Level(rawValue: parts[0]),
            let pixelsPerPoint = Double(parts[2])
        else {
            print("RECALL_BENCH_OCR must be level,correction,pixelsPerPoint, like accurate,0,1.0")
            return
        }
        let recognizer = VisionTextRecognizer(level: level, usesLanguageCorrection: parts[1] == "1")
        let runs = 3
        let base = footprint()
        for size in sizes {
            let width = Int(size.points.width * 2)
            let height = Int(size.points.height * 2)
            let lines = lines(count: Int(size.points.height / 20) - 2)
            guard
                let buffer = TextPicture.pixelBuffer(
                    lines,
                    width: width,
                    height: height,
                    fontSize: 26
                )
            else { continue }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            var text = ""
            var cropMilliseconds = 0.0
            let measured = try measure("\(spec) \(size.name)", calls: runs, warmup: 1) {
                let started = Clock.wall()
                guard
                    let image = LumaCrop.image(
                        from: buffer,
                        rect: rect,
                        scale: pixelsPerPoint / 2
                    )
                else { return }
                cropMilliseconds = (Clock.wall() - started) * 1_000
                text = try recognizer.recognize(image, cancel: RecognitionCancel())
            }
            let found = recall(expected: lines, found: text)
            print(
                measured.line(perSecond: 1.0 / 5, rateLabel: "1/5s")
                    + String(
                        format: "  crop %.1f ms  words %.1f %%  peak %.0f MB (+%.0f)",
                        cropMilliseconds,
                        found * 100,
                        Double(peakFootprint()) / 1_048_576,
                        Double(peakFootprint() - base) / 1_048_576
                    )
            )
        }
    }

    static func lines(count: Int) -> [String] {
        var random = SeededRandom(state: 11)
        return (0..<count).map { _ in
            MadeUpText.sentence(&random, words: 6 + Int(random.next() % 8))
        }
    }

    static func recall(expected: [String], found: String) -> Double {
        let want = expected.flatMap { $0.split(separator: " ") }.map { $0.lowercased() }
        var have: [String: Int] = [:]
        for word in found.lowercased().split(whereSeparator: { !$0.isLetter }) {
            have[String(word), default: 0] += 1
        }
        var hits = 0
        for word in want where have[word, default: 0] > 0 {
            have[word, default: 0] -= 1
            hits += 1
        }
        return want.isEmpty ? 0 : Double(hits) / Double(want.count)
    }

    static func footprint() -> UInt64 {
        vmInfo()?.phys_footprint ?? 0
    }

    static func peakFootprint() -> UInt64 {
        UInt64(max(0, vmInfo()?.ledger_phys_footprint_peak ?? 0))
    }

    private static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
}

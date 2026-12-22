import CoreGraphics
import CoreText
import Foundation
import Vision

@testable import RecallScreen

enum ChangedPart {
    struct Line {
        var top: Double
        var bottom: Double
        var left: Double
        var text: String
    }

    struct Page {
        var lines: [String]
        var noise: UInt64?
        var dark = false
    }

    static let width = 1_470
    static let height = 956

    static func draw(_ page: Page) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(gray: page.dark ? 0.12 : 0.98, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: page.dark ? 0.9 : 0.1, alpha: 1),
        ]
        for (index, line) in page.lines.enumerated() where !line.isEmpty {
            context.textPosition = CGPoint(x: 30, y: height - 40 - index * 22)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        if let noise = page.noise {
            var random = Seeded(state: noise)
            for column in 0..<20 {
                for row in 0..<12 {
                    context.setFillColor(CGColor(gray: Double(random.next() % 100) / 100, alpha: 1))
                    context.fill(CGRect(x: 1_060 + column * 18, y: 560 + row * 18, width: 18, height: 18))
                }
            }
        }
        return context.makeImage()!
    }

    static func read(_ image: CGImage, from top: Int = 0) throws -> [Line] {
        try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            let high = Double(image.height)
            return (request.results ?? []).compactMap { found in
                guard let text = found.topCandidates(1).first?.string else { return nil }
                return Line(
                    top: Double(top) + (1 - found.boundingBox.maxY) * high,
                    bottom: Double(top) + (1 - found.boundingBox.minY) * high,
                    left: found.boundingBox.minX, text: text
                )
            }
        }
    }

    static func gray(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    static func changedBands(_ old: [UInt8], _ new: [UInt8]) -> [Range<Int>] {
        func row(_ pixels: [UInt8], _ y: Int) -> ArraySlice<UInt8> { pixels[(y * width)..<((y + 1) * width)] }
        func flat(_ y: Int) -> Bool {
            [old, new].allSatisfy { pixels in
                let line = row(pixels, y)
                return Int(line.max() ?? 0) - Int(line.min() ?? 0) < 12
            }
        }
        var bands: [Range<Int>] = []
        var y = 0
        while y < height {
            guard row(old, y) != row(new, y) else { y += 1; continue }
            var top = y
            var bottom = y + 1
            while top > 0, !flat(top - 1) { top -= 1 }
            while bottom < height, !flat(bottom) || row(old, bottom) != row(new, bottom) { bottom += 1 }
            let band = max(0, top - 8)..<min(height, bottom + 8)
            if let last = bands.last, band.lowerBound <= last.upperBound {
                bands[bands.count - 1] = last.lowerBound..<max(last.upperBound, band.upperBound)
            } else {
                bands.append(band)
            }
            y = bottom
        }
        return bands
    }

    static func text(_ lines: [Line]) -> [String] {
        lines.sorted { ($0.top.rounded(), $0.left) < ($1.top.rounded(), $1.left) }.flatMap { LightRuns.words($0.text) }
    }

    static func found(_ heard: [String], _ truth: [String]) -> Int {
        var left = Dictionary(heard.map { ($0, 1) }, uniquingKeysWith: +)
        return truth.count { word in
            guard (left[word] ?? 0) > 0 else { return false }
            left[word]! -= 1
            return true
        }
    }

    static func pages(_ scene: String, steps: Int) -> [Page] {
        var random = Seeded(state: 21)
        func line(_ count: Int = 12) -> String {
            (0..<count).map { _ in LightRuns.vocabulary[Int(random.next() % UInt64(LightRuns.vocabulary.count))] }.joined(separator: " ")
        }
        var page = Page(lines: (0..<(scene == "typing" ? 12 : 40)).map { _ in line(scene == "corner" ? 9 : 12) }, dark: scene == "terminal")
        var all = [page]
        for step in 1..<steps {
            switch scene {
            case "typing": page.lines.append(line(5 + step % 7))
            case "terminal": page.lines = Array(page.lines.dropFirst(1)) + [line()]
            case "counter": page.lines[39] = "elapsed \(step * 5) seconds " + line(4)
            case "corner": page.noise = UInt64(step)
            case "edits": page.lines[Int(random.next() % 40)] = line()
            default: page.lines = (0..<40).map { _ in line() }
            }
            all.append(page)
        }
        return all
    }

    static func run(_ scene: String, steps: Int) throws {
        let pages = pages(scene, steps: steps)
        let images = pages.map(draw)
        _ = try read(images[0])
        var kept = try read(images[0])
        var before = gray(images[0])
        var wholeCPU = 0.0
        var partCPU = 0.0
        var wholeRight = 0
        var partRight = 0
        var shown = 0
        var same = 0
        var lost = 0
        var fallbacks = 0
        var share = 0.0
        for step in 1..<steps {
            let truth = pages[step].lines.flatMap { LightRuns.words($0) }
            var start = Usage.of().cpu
            let whole = try read(images[step])
            wholeCPU += Usage.of().cpu - start
            start = Usage.of().cpu
            let now = gray(images[step])
            let bands = changedBands(before, now)
            let tall = bands.reduce(0) { $0 + $1.count }
            if tall * 10 > height * 6 {
                kept = try read(images[step])
                fallbacks += 1
            } else {
                kept.removeAll { line in bands.contains { Double($0.lowerBound) < line.bottom - 3 && line.top + 3 < Double($0.upperBound) } }
                for band in bands {
                    guard let part = images[step].cropping(to: CGRect(x: 0, y: band.lowerBound, width: width, height: band.count)) else { continue }
                    kept += try read(part, from: band.lowerBound)
                }
            }
            before = now
            partCPU += Usage.of().cpu - start
            share += Double(tall) / Double(height)
            let (all, some) = (text(whole), text(kept))
            wholeRight += found(all, truth)
            partRight += found(some, truth)
            lost += all.count - found(some, all)
            same += all.sorted() == some.sorted() ? 1 : 0
            shown += truth.count
        }
        let count = Double(steps - 1)
        say(
            "changed_part \(scene): whole_cpu_ms \(f(wholeCPU * 1_000 / count)) part_cpu_ms \(f(partCPU * 1_000 / count)) height_read \(f(share / count * 100))% "
                + "whole_reads_instead \(fallbacks) of \(steps - 1) right_whole \(wholeRight) right_part \(partRight) of \(shown) same_words \(same) of \(steps - 1) words_missing_from_part \(lost)"
        )
    }
}

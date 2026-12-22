import CoreGraphics
import CoreText
import CoreVideo
import Foundation

@testable import RecallScreen

enum Show: String, CaseIterable {
    case still, typing, scroll, video
}

struct Noise {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

final class Painter {
    let width: Int
    let height: Int
    let show: Show
    private let pages = 6
    private let page: UnsafeMutablePointer<UInt8>
    private let film: UnsafeMutablePointer<UInt8>
    private let filmWidth: Int
    private let filmHeight: Int
    private var ring: [CVPixelBuffer] = []
    private var turn = 0
    private var typed = ""
    private var noise = Noise(state: 11)
    private let font: CTFont
    private let lineHeight: Int

    static let words = [
        "the", "and", "review", "budget", "meeting", "notes", "quarter", "plan", "draft", "update",
        "status", "ticket", "invoice", "design", "chart", "report", "launch", "week", "travel",
    ]

    init(width: Int, height: Int, show: Show) {
        self.width = width
        self.height = height
        self.show = show
        let size = max(7, CGFloat(height) / 110)
        font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        lineHeight = Int(size * 1.5)
        page = .allocate(capacity: width * height * pages)
        filmWidth = width * 2
        filmHeight = height * 2
        film = .allocate(capacity: filmWidth * filmHeight)
        page.initialize(repeating: 255, count: width * height * pages)
        film.initialize(repeating: 90, count: filmWidth * filmHeight)
        fillPage()
        if show == .video { fillFilm() }
        for _ in 0..<4 { if let buffer = PixelBuffers.make(width: width, height: height) { ring.append(buffer) } }
    }

    deinit {
        page.deallocate()
        film.deallocate()
    }

    private func sentence(_ count: Int) -> String {
        (0..<count).map { _ in Self.words[Int(noise.next() % UInt64(Self.words.count))] }
            .joined(separator: " ")
    }

    private func write(_ text: String, x: Int, y: Int, in memory: UnsafeMutableRawPointer, rowBytes: Int, rows: Int) {
        guard
            let context = CGContext(
                data: memory, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
        )
        context.textPosition = CGPoint(x: CGFloat(x), y: CGFloat(rows - y - lineHeight + 3))
        CTLineDraw(line, context)
    }

    private func fillPage() {
        let rows = height * pages
        var y = 40
        while y < rows - lineHeight {
            write(sentence(14 + Int(noise.next() % 8)), x: width / 5, y: y, in: page, rowBytes: width, rows: rows)
            y += lineHeight * (noise.next() % 7 == 0 ? 2 : 1)
        }
    }

    private func fillFilm() {
        for (cell, weight) in [(160, 90.0), (40, 45.0), (10, 20.0), (3, 8.0)] {
            let columns = filmWidth / cell + 2
            let rows = filmHeight / cell + 2
            let grid = (0..<(columns * rows)).map { _ in Double(noise.next() % 1_000) / 1_000 - 0.5 }
            for y in 0..<filmHeight {
                let top = y / cell
                let down = Double(y % cell) / Double(cell)
                for x in 0..<filmWidth {
                    let left = x / cell
                    let across = Double(x % cell) / Double(cell)
                    let here = top * columns + left
                    let a: Double = grid[here] * (1 - across) + grid[here + 1] * across
                    let below = here + columns
                    let b: Double = grid[below] * (1 - across) + grid[below + 1] * across
                    let mixed: Double = a * (1 - down) + b * down
                    let value: Double = Double(film[y * filmWidth + x]) + mixed * weight
                    film[y * filmWidth + x] = UInt8(max(16, min(235, value)))
                }
            }
        }
    }

    func next(_ step: Int) -> CVPixelBuffer {
        let buffer = ring[turn % ring.count]
        turn += 1
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let top = show == .scroll ? (step * lineHeight * 9) % (height * (pages - 1)) : 0
        for y in 0..<height { memcpy(luma + y * rowBytes, page + (top + y) * width, width) }
        for y in 0..<(height / 2) { memset(chroma + y * chromaBytes, 128, width) }
        switch show {
        case .scroll: break
        case .still, .typing:
            let y = height / 2 / lineHeight * lineHeight
            for row in y..<(y + lineHeight) { memset(luma + row * rowBytes, 255, width) }
            if show == .typing {
                typed += (typed.isEmpty ? "" : " ") + sentence(2)
                if typed.count > 110 { typed = sentence(1) }
                write(typed, x: width / 5, y: y, in: luma, rowBytes: rowBytes, rows: height)
            }
            if step % 2 == 0 {
                for row in y..<(y + lineHeight) { memset(luma + row * rowBytes + width / 6, 20, 2) }
            }
        case .video:
            let boxWidth = width * 7 / 10 / 2 * 2
            let boxHeight = height * 7 / 10 / 2 * 2
            let left = width / 10 / 2 * 2
            let down = height / 10 / 2 * 2
            let fromX = (step * 53) % (filmWidth - boxWidth)
            let fromY = (step * 29) % (filmHeight - boxHeight)
            for y in 0..<boxHeight {
                memcpy(
                    luma + (down + y) * rowBytes + left, film + (fromY + y) * filmWidth + fromX, boxWidth
                )
            }
            for y in 0..<(boxHeight / 2) {
                let row = film + (fromY / 2 + y) * filmWidth + fromX / 2
                let target = chroma + (down / 2 + y) * chromaBytes + left
                for x in 0..<boxWidth { target[x] = UInt8(96 + Int(row[x]) / 4) }
            }
        }
        return buffer
    }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum VisualCheckCard {
    static let length = 6
    static let mimeType = "image/png"
    static let width = 520
    static let height = 220

    private static let lit: [[Int]] = [
        [0, 1, 2, 3, 4, 5], [1, 2], [0, 1, 6, 4, 3], [0, 1, 6, 2, 3], [5, 6, 1, 2],
        [0, 5, 6, 2, 3], [0, 5, 6, 4, 3, 2], [0, 1, 2], [0, 1, 2, 3, 4, 5, 6],
        [0, 1, 2, 3, 5, 6],
    ]

    static func code() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(
            (0..<length).map { _ in
                Character(String(Int.random(in: 0...9, using: &generator)))
            }
        )
    }

    static func png(_ code: String) -> Data? {
        let values = code.compactMap(\.wholeNumberValue)
        guard values.count == length, code.count == length,
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        let digit = CGSize(width: 56, height: 110)
        let gap = 24.0
        let total = Double(length) * digit.width + Double(length - 1) * gap
        var origin = CGPoint(
            x: (Double(width) - total) / 2,
            y: (Double(height) - digit.height) / 2
        )
        for value in values {
            for segment in lit[value] {
                context.fill(rect(segment, in: CGRect(origin: origin, size: digit)))
            }
            origin.x += digit.width + gap
        }
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func rect(_ segment: Int, in box: CGRect) -> CGRect {
        let stroke = 14.0
        let half = box.height / 2
        switch segment {
        case 0:
            return CGRect(x: box.minX, y: box.maxY - stroke, width: box.width, height: stroke)
        case 1:
            return CGRect(x: box.maxX - stroke, y: box.minY + half, width: stroke, height: half)
        case 2:
            return CGRect(x: box.maxX - stroke, y: box.minY, width: stroke, height: half)
        case 3:
            return CGRect(x: box.minX, y: box.minY, width: box.width, height: stroke)
        case 4:
            return CGRect(x: box.minX, y: box.minY, width: stroke, height: half)
        case 5:
            return CGRect(x: box.minX, y: box.minY + half, width: stroke, height: half)
        default:
            return CGRect(
                x: box.minX,
                y: box.minY + half - stroke / 2,
                width: box.width,
                height: stroke
            )
        }
    }
}

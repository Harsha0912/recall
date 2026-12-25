import Foundation
import RecallCore

@testable import RecallScreen

final class MadeFeed: ScreenSnapshotProvider {
    var current: ScreenSnapshot?
    func snapshot() throws -> ScreenSnapshot? { current }
}

enum Parts {
    static func lines(_ count: Int, _ perLine: Int) -> [String] {
        var words = Words()
        return (0..<count).map { _ in words.sentence(perLine) }
    }

    static func code() -> [String] {
        var code: [String] = []
        var words = Words(state: 9)
        for index in 0..<900 {
            switch index % 6 {
            case 0: code.append("    let token\(index) = cache[\"key\(index)\"] ?? \"none\"")
            case 1: code.append("    guard user.password.count > \(index) else { return }")
            case 2: code.append("GET /items/\(index)?page=\(index % 90)&sort=name HTTP/1.1")
            case 3:
                code.append(
                    "2026-12-22 01:\(10 + index % 49):07 info pin \(index): " + words.sentence(3)
                )
            case 4: code.append("    card.number = format(\(index * 7_919), style: .short)")
            default: code.append("    // " + words.sentence(6))
            }
        }
        return code.joined(separator: "\n").prefix(50_000).split(separator: "\n").map(String.init)
    }

    static func snapshot(_ text: String, _ step: Int) -> ScreenSnapshot {
        ScreenSnapshot(
            appName: "Stage",
            bundleID: "test.example.stage",
            windowTitle: "Window",
            text: text,
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(step) * 2)
        )
    }
}

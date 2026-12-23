import Foundation
import RecallCore
import RecallScreen

enum MomentMerge {
    enum Kind {
        case grown
        case scrolled
    }

    static let maximumGap: TimeInterval = 60
    static let maximumMergedCharacters = 20_000

    static func kind(
        lastSaved: ScreenSnapshot,
        lastSavedAt: Date,
        next: ScreenSnapshot
    ) -> Kind? {
        guard lastSaved.bundleID == next.bundleID,
            lastSaved.windowTitle == next.windowTitle,
            lastSaved.url == next.url,
            next.capturedAt.timeIntervalSince(lastSavedAt) < maximumGap
        else {
            return nil
        }
        if keepsEveryLine(old: lastSaved.text, new: next.text) {
            return .grown
        }
        return sharesMostLines(old: lastSaved.text, new: next.text) ? .scrolled : nil
    }

    static func sharesMostLines(old: String, new: String) -> Bool {
        holdsMostLines(of: new, Set(lines(of: old)))
    }

    static func mostlyShown(_ parts: [Moment], on screen: String) -> [Moment] {
        let shown = Set(lines(of: screen))
        return parts.filter { holdsMostLines(of: $0.text, shown) }
    }

    private static func holdsMostLines(of text: String, _ known: Set<String>) -> Bool {
        let all = lines(of: text)
        let shared = all.filter(known.contains).count
        return shared > 0 && shared * 2 >= all.count
    }

    static func carry(_ old: String, into new: String, except shown: String = "") -> String {
        var seen = Set(lines(of: new) + lines(of: shown))
        let gone = lines(of: old).filter { seen.insert($0).inserted }
        return gone.isEmpty ? new : new + "\n" + gone.joined(separator: "\n")
    }

    static func newLines(in screen: String, besides seen: [String]) -> String {
        var known = Set(seen.flatMap(lines(of:)))
        return lines(of: screen).filter { known.insert($0).inserted }.joined(separator: "\n")
    }

    static func extend(
        _ text: String,
        from oldScreen: String,
        to newScreen: String,
        grown: Bool
    ) -> String {
        let shown = Set(lines(of: newScreen))
        let grownAway: Set<String> = grown ? Set(lines(of: oldScreen)).subtracting(shown) : []
        let kept = lines(of: text).filter { !grownAway.contains($0) }
        let added = newLines(in: newScreen, besides: [text, oldScreen])
        return (added.isEmpty ? kept : kept + [added]).joined(separator: "\n")
    }

    static func keepsEveryLine(old: String, new: String) -> Bool {
        let oldLines = lines(of: old)
        let oldSet = Set(oldLines)
        let newLines = lines(of: new)
        let newSet = Set(newLines)
        let missing = oldLines.filter { !newSet.contains($0) }
        switch missing.count {
        case 0:
            return true
        case 1:
            guard let index = oldLines.firstIndex(of: missing[0]), index < newLines.count
            else {
                return false
            }
            let grown = newLines[index]
            return !oldSet.contains(grown) && grown.hasPrefix(missing[0])
        default:
            return false
        }
    }

    private static func lines(of text: String) -> [String] {
        text.unicodeScalars.split(whereSeparator: isLineBreak).compactMap(trimmed)
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    private static let whitespace = CharacterSet.whitespaces

    private static func trimmed(_ line: Substring.UnicodeScalarView) -> String? {
        guard let first = line.firstIndex(where: { !whitespace.contains($0) }),
            let last = line.lastIndex(where: { !whitespace.contains($0) })
        else {
            return nil
        }
        return String(line[first...last])
    }
}

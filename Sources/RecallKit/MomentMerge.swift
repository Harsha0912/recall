import Foundation
import RecallScreen

enum MomentMerge {
    static let maximumGap: TimeInterval = 60

    static func shouldUpdate(
        lastSaved: ScreenSnapshot,
        lastSavedAt: Date,
        next: ScreenSnapshot
    ) -> Bool {
        guard lastSaved.bundleID == next.bundleID,
            lastSaved.windowTitle == next.windowTitle,
            lastSaved.url == next.url,
            next.capturedAt.timeIntervalSince(lastSavedAt) < maximumGap
        else {
            return false
        }
        return keepsEveryLine(old: lastSaved.text, new: next.text)
    }

    static func keepsEveryLine(old: String, new: String) -> Bool {
        let newLines = lines(of: new)
        let newSet = Set(newLines)
        let missing = lines(of: old).filter { !newSet.contains($0) }
        switch missing.count {
        case 0:
            return true
        case 1:
            return newLines.contains { $0.hasPrefix(missing[0]) }
        default:
            return false
        }
    }

    private static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

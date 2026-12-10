import Foundation
import RecallScreen

/// Decides when a new snapshot should update the last saved moment instead
/// of adding a row.
///
/// While a chat reply streams in, the same window changes every tick by a
/// few words. Saving each tick gives a dozen near-copies that all show up in
/// search. We update the last row only when nothing searchable would be lost:
/// - same app, window title and URL,
/// - the last save or update was less than `maximumGap` ago,
/// - every line of the old text is still on screen, except at most one line
///   that grew (the line being typed).
///
/// Lines that scrolled away fail the last rule, so they stay in their own
/// row and remain searchable.
enum MomentMerge {
    /// How recent the last save must be. Longer than this and it is a new moment.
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

    /// True when each old line is in the new text, apart from at most one old
    /// line that the new text extends.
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
            // An old line that only starts with the missing one did not grow.
            return newLines.contains { !oldSet.contains($0) && $0.hasPrefix(missing[0]) }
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

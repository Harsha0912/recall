import Foundation
import RecallCore

nonisolated struct MeetingAccess: Sendable {
    let exclusions: ExclusionList
    let hidden: ShareFilter

    func offersMeet(in browser: MeetBrowser, at date: Date = Date()) -> Bool {
        let bundleID = browser.rawValue
        return exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: "",
            url: MeetCall.site
        ) == nil && !hidden.hides(bundleID: bundleID, url: MeetCall.site, at: date, through: date)
    }

    func mayRead(windowTitle title: String?) -> Bool {
        guard !exclusions.recordsPrivateWindows else { return true }
        guard let title, !title.isEmpty else { return false }
        return !exclusions.isPrivateWindow(title: title)
    }
}

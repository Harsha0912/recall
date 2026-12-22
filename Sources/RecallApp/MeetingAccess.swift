import Foundation
import RecallCore
import RecallStorage

nonisolated struct MeetingAccess: Sendable {
    let exclusions: ExclusionList
    let hidden: ShareFilter

    func hears(_ app: MeetingApp, at date: Date = Date()) -> Bool {
        guard let bundleID = app.bundleID else { return false }
        return exclusions.exclusionReason(bundleID: bundleID, windowTitle: "", url: nil) == nil
            && !hidden.hides(bundleID: bundleID, url: nil, at: date, through: date)
    }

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

extension MeetingAccess {
    nonisolated init?(_ context: CaptureContext) {
        guard let hidden = try? TimelineLocalScreen.hidden(in: context) else { return nil }
        self.init(exclusions: context.config.exclusions, hidden: hidden)
    }
}

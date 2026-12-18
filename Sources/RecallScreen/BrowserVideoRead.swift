import RecallCore

enum BrowserVideoRead: Equatable, Sendable {
    case cleared
    case localOnly
    case leftOut(AudioDoubt?)

    init(
        window: ScreenWindow,
        app: ScreenApp,
        reads: BrowserWindowReads,
        exclusions: ExclusionList,
        unreadAddress: UnreadAddressPolicy = .leaveOut
    ) {
        let name = app.displayName
        let id = window.windowID
        let titlePrivacy = reads.titlePrivacy(of: id, exclusions: exclusions)
        if exclusions.isPrivateWindow(title: window.title) || titlePrivacy == .privateWindow
            || ScreenPrivacy.isAlwaysPrivate(bundleID: app.bundleID, exclusions: exclusions)
        {
            self = .leftOut(.privateWindow(app: name))
            return
        }
        let address = reads.addresses[id]
        let page = address ?? reads.sourceViews[id]
        if exclusions.exclusionReason(bundleID: app.bundleID, windowTitle: "", url: page) != nil {
            self = .leftOut(.blockedSite(app: name))
            return
        }
        guard window.isOnScreen else {
            self = .leftOut(nil)
            return
        }
        guard reads.trusted else {
            self = .leftOut(.noAccessibility)
            return
        }
        guard address != nil, titlePrivacy == .notPrivate else {
            let isOwnPage = reads.internalPages.contains(id) || reads.sourceViews[id] != nil
            if unreadAddress == .keepLocalOnly, !isOwnPage, reads.unreadable.contains(id),
                let title = reads.unreadAddressTitles[id],
                !exclusions.isPrivateWindow(title: title)
            {
                self = .localOnly
                return
            }
            self = .leftOut(
                isOwnPage && titlePrivacy == .notPrivate ? nil : .unreadWindow(app: name)
            )
            return
        }
        self = .cleared
    }
}

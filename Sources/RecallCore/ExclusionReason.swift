/// Why a screen moment was dropped instead of saved.
///
/// The app can show this to the user ("paused: private window") so a gap in
/// their history never looks like a bug.
public enum ExclusionReason: Equatable, Sendable {
    /// The app in front is on the blocked list, such as a password manager.
    case blockedApp(bundleID: String)
    /// The window looks like a private or incognito browser window.
    case privateWindow
    /// The page is on a blocked website. Holds the list entry that matched.
    case blockedHost(String)
    /// A browser is in front, but we could not read the page address, so we
    /// cannot tell whether the site is blocked. We skip it to be safe.
    case browserURLUnavailable
}

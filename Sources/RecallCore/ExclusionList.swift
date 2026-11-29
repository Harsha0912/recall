import Foundation

/// Decides which screen moments Recall must never save.
///
/// We check this before redaction and before storage, so excluded text is
/// dropped right away and never written anywhere.
public struct ExclusionList: Equatable, Codable, Sendable {
    /// Apps to skip, by bundle ID (for example `com.1password.1password`).
    public var bundleIDs: Set<String>

    /// Websites to skip. `bank.com` blocks `bank.com` and every subdomain,
    /// such as `www.bank.com`, but not `notbank.com`. Users add their own
    /// entries here next to the defaults.
    public var hosts: [String]

    /// Words that show up in the title of a private browser window.
    /// Matching ignores upper and lower case.
    public var privateWindowMarkers: [String]

    public init(bundleIDs: Set<String>, hosts: [String], privateWindowMarkers: [String]) {
        self.bundleIDs = bundleIDs
        self.hosts = hosts
        self.privateWindowMarkers = privateWindowMarkers
    }

    /// A safe starting list: password managers, a few banking and health
    /// sites, and the private window titles of the common browsers.
    public static let defaults = ExclusionList(
        bundleIDs: defaultBundleIDs,
        hosts: defaultHosts,
        privateWindowMarkers: defaultPrivateWindowMarkers
    )

    /// Returns why this moment must not be saved, or nil when it is fine to keep.
    ///
    /// The app check runs first because it needs no window title or URL, so a
    /// password manager is dropped even when its window cannot be read.
    public func exclusionReason(
        bundleID: String,
        windowTitle: String,
        url: String?
    ) -> ExclusionReason? {
        if excludesApp(bundleID: bundleID) {
            return .blockedApp(bundleID: bundleID)
        }
        if isPrivateWindow(title: windowTitle) {
            return .privateWindow
        }
        if let host = blockedHost(for: url) {
            return .blockedHost(host)
        }
        return nil
    }

    /// True when this moment must not be saved.
    public func shouldExclude(bundleID: String, windowTitle: String, url: String?) -> Bool {
        exclusionReason(bundleID: bundleID, windowTitle: windowTitle, url: url) != nil
    }

    public func excludesApp(bundleID: String) -> Bool {
        bundleIDs.contains(bundleID)
    }

    public func isPrivateWindow(title: String) -> Bool {
        privateWindowMarkers.contains { marker in
            title.localizedCaseInsensitiveContains(marker)
        }
    }

    public func excludesURL(_ url: String?) -> Bool {
        blockedHost(for: url) != nil
    }

    /// The list entry that blocks this URL, if any.
    private func blockedHost(for url: String?) -> String? {
        guard let url, let host = URL(string: url)?.host()?.lowercased() else {
            return nil
        }
        return hosts.first { entry in
            let blockedHost = entry.lowercased()
            return host == blockedHost || host.hasSuffix("." + blockedHost)
        }
    }
}

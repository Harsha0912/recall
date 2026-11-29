import Foundation

/// Decides which screen moments Recall must never save.
///
/// We check this before redaction and before storage, so excluded text is
/// dropped right away and never written anywhere.
public struct ExclusionList: Equatable, Codable, Sendable {
    /// Apps to skip, by bundle ID (for example `com.1password.1password`).
    public var bundleIDs: Set<String>

    /// Websites to skip. `bank.com` blocks `bank.com` and every subdomain,
    /// such as `www.bank.com`, but not `notbank.com`.
    public var hosts: [String]

    /// Words that show up in the title of a private browser window.
    /// Matching ignores upper and lower case.
    public var privateWindowMarkers: [String]

    public init(bundleIDs: Set<String>, hosts: [String], privateWindowMarkers: [String]) {
        self.bundleIDs = bundleIDs
        self.hosts = hosts
        self.privateWindowMarkers = privateWindowMarkers
    }

    /// A safe starting list: password managers, the Keychain app and the
    /// private window titles of the common browsers.
    public static let defaults = ExclusionList(
        bundleIDs: [
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "com.apple.keychainaccess",
            "com.apple.Passwords",
        ],
        hosts: [],
        privateWindowMarkers: [
            "Private Browsing",
            "Incognito",
            "InPrivate",
        ]
    )

    /// True when this moment must not be saved.
    public func shouldExclude(bundleID: String, windowTitle: String, url: String?) -> Bool {
        excludesApp(bundleID: bundleID)
            || isPrivateWindow(title: windowTitle)
            || excludesURL(url)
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
        guard let url, let host = URL(string: url)?.host()?.lowercased() else {
            return false
        }
        return hosts.contains { entry in
            let blockedHost = entry.lowercased()
            return host == blockedHost || host.hasSuffix("." + blockedHost)
        }
    }
}

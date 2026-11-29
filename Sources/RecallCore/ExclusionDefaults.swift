/// The starting values for `ExclusionList.defaults`.
///
/// They live in their own file so adding an app or a site is a one-line change
/// that is easy to review.
extension ExclusionList {
    /// Password managers. Their windows are full of secrets, so we skip the
    /// whole app instead of trusting the redactor to catch everything.
    static let defaultBundleIDs: Set<String> = [
        "com.1password.1password",  // 1Password 8
        "com.agilebits.onepassword7",  // 1Password 7
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",  // the Passwords app in macOS 15 and newer
        "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal",  // Dashlane from the Mac App Store
        "org.keepassxc.keepassxc",
        "com.hicknhacksoftware.MacPass",
        "com.keepersecurity.passwordmanager",
        "in.sinew.Enpass-Desktop",
        "me.proton.pass.electron",
    ]

    /// A small starter list of banking and health sites. It is not meant to be
    /// complete. People add their own bank and doctor's portal to
    /// `excludedHosts` in `config.json` (see `UserSettings`).
    static let defaultHosts: [String] = [
        // Banking and payments
        "chase.com",
        "bankofamerica.com",
        "wellsfargo.com",
        "citi.com",
        "capitalone.com",
        "americanexpress.com",
        "discover.com",
        "usbank.com",
        "paypal.com",
        "venmo.com",
        "schwab.com",
        "fidelity.com",
        "vanguard.com",
        // Health
        "healthcare.gov",
        "kp.org",
    ]

    /// Words browsers put in the title of a private window.
    /// Firefox says "Private Browsing", Chrome and Arc say "Incognito",
    /// Edge says "InPrivate".
    static let defaultPrivateWindowMarkers: [String] = [
        "Private Browsing",
        "Incognito",
        "InPrivate",
    ]
}

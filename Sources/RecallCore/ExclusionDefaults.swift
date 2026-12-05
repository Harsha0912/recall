/// The starting values for `ExclusionList.defaults`.
///
/// They live in their own file so adding an app or a site is a one-line change
/// that is easy to review.
extension ExclusionList {
    /// Password managers and authenticator apps. Their windows are full of
    /// secrets, so we skip the whole app instead of trusting the redactor to
    /// catch everything.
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
        // Strongbox and KeePassium are universal purchases, so the Mac app
        // uses the same ID as the iPhone app.
        "com.markmcguill.strongbox",
        "com.markmcguill.strongbox.pro",
        "com.markmcguill.strongbox.mac",  // Strongbox (Non-Universal), Mac only
        "com.markmcguill.strongbox.mac.pro",  // Strongbox Pro (Non-Universal)
        "com.keepassium.ios",
        "com.keepassium.ios.pro",
        "com.keepassium.intune",  // KeePassium for Intune
        "com.nordsec.nordpass",
        "com.sibersystems.RoboFormMac",
        "com.SiberSystems.RoboForm",  // an earlier RoboForm ID its helpers still use
        "com.authy.authy-mac",  // Authy Desktop, discontinued in March 2024
    ]

    /// Password manager web vaults, plus a small starter list of banking and
    /// health sites. The bank and health part is not meant to be complete.
    /// People add their own bank and doctor's portal to `excludedHosts` in
    /// `config.json` (see `UserSettings`).
    static let defaultHosts: [String] = [
        // Password manager web vaults. 1Password team vaults can be on any
        // subdomain, and LastPass and Keeper serve the vault from their main
        // site, so those whole sites are blocked on purpose, help pages
        // included. The others have their own vault host, so the rest of
        // their site is still captured.
        "1password.com",
        "1password.ca",
        "1password.eu",
        "vault.bitwarden.com",
        "vault.bitwarden.eu",
        "lastpass.com",
        "lastpass.eu",
        "passwords.google.com",
        "app.dashlane.com",
        "keepersecurity.com",
        "keepersecurity.eu",
        "keepersecurity.com.au",
        "keepersecurity.ca",
        "keepersecurity.jp",
        "keepersecurity.us",  // Keeper GovCloud
        "pass.proton.me",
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

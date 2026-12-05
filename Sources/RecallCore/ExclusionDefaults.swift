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

    /// Words browsers put in the title of a private window, in English and
    /// about 20 other common languages. Matching ignores case but not accents.
    /// An ordinary window whose title contains one of these, like
    /// "Notes (Private)", is skipped too, which is the safe direction.
    ///
    /// The translations are copied from each browser's own string files:
    /// Chrome and Brave add " (Incognito)" or " (Private)" to the title, and
    /// Firefox on the Mac adds " — Private Browsing". Japanese and Simplified
    /// Chinese Chrome use full-width parentheses with no space, so keep those
    /// entries as they are. A translation that another entry already
    /// contains, like Italian "In incognito", is left out. Edge and Safari
    /// translations are not public, so only their English titles are covered.
    static let defaultPrivateWindowMarkers: [String] = [
        "Private Browsing",  // Firefox and Safari
        "Incognito",  // Chrome and Arc
        "InPrivate",  // Edge
        "(Private)",  // Brave
        // Chrome
        "(anonym)",  // German
        "(incógnito)",  // Spanish
        "(Modo anônimo)",  // Portuguese (Brazil)
        "(Navegação anónima)",  // Portuguese (Portugal)
        "（シークレット モード）",  // Japanese
        "(시크릿 모드)",  // Korean
        "（无痕）",  // Chinese (Simplified), also Brave
        "(無痕模式)",  // Chinese (Traditional), also Brave
        "(инкогнито)",  // Russian
        "(Gizli mod)",  // Turkish
        "(Inkognito)",  // Swedish, Danish, Norwegian
        "(Anonymní režim)",  // Czech
        "(Анонімний перегляд)",  // Ukrainian
        // Firefox
        "Privater Modus",  // German
        "Navigation privée",  // French, also Chrome and Brave
        "Navegación privada",  // Spanish
        "Navigazione anonima",  // Italian
        "Navegação privativa",  // Portuguese (Brazil)
        "Navegação privada",  // Portuguese (Portugal), also Brave
        "Privénavigatie",  // Dutch
        "プライベートブラウジング",  // Japanese
        "사생활 보호 모드",  // Korean
        "隐私浏览",  // Chinese (Simplified)
        "隱私瀏覽模式",  // Chinese (Traditional)
        "Приватный просмотр",  // Russian
        "Tryb prywatny",  // Polish
        "Gizli Gezinti",  // Turkish
        "Privat surfning",  // Swedish
        "Privat browsing",  // Danish
        "Privat nettlesing",  // Norwegian
        "Yksityinen selaus",  // Finnish
        "Anonymní prohlížení",  // Czech
        "Приватний перегляд",  // Ukrainian
        // Brave
        "(Privat)",  // German, Swedish, Danish, Norwegian
        "(Privado)",  // Spanish, Portuguese (Brazil)
        "(Privato)",  // Italian
        "(Privé)",  // Dutch
        "(プライベート)",  // Japanese
        "(시크릿)",  // Korean
        "(Приватное)",  // Russian
        "(Prywatny)",  // Polish
        "(Kişisel)",  // Turkish
        "(Yksityinen)",  // Finnish
        "(Soukomé)",  // Czech
        "(Приватне)",  // Ukrainian
    ]
}

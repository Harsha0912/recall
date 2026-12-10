import Foundation

extension RedactionRule {
    /// A whole PEM or PGP private key block, from BEGIN to END.
    ///
    /// Covers `-----BEGIN RSA PRIVATE KEY-----`, `-----BEGIN PRIVATE KEY-----`
    /// and `-----BEGIN PGP PRIVATE KEY BLOCK-----`. If the END line is
    /// missing, because the key was cut off on screen, everything after BEGIN
    /// is masked to be safe.
    public static let privateKey = RedactionRule(
        name: "Private key block",
        label: "private-key",
        regex: #"-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----[\s\S]*?"#
            + #"(?:-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----|\z)"#
    )

    /// The bottom of a private key whose BEGIN line scrolled off screen.
    ///
    /// The END line is not secret, but the base64 lines right above it are
    /// the key. This masks those lines and the END line. It walks up through
    /// at most 400 lines of up to 100 base64 characters each. Each line may
    /// start with indentation or a quote or list marker (`keyLinePrefix`) and
    /// end in spaces or tabs.
    ///
    /// A line with a quote or list marker counts as key body only when it has
    /// at least 40 base64 characters, so a list like `- Inbox` or a reply
    /// like `> cheers` above a key stays visible. The key's last line and a
    /// PGP `=Ab3d` checksum line may be short.
    ///
    /// The lookbehind stops a match from starting in the middle of the key:
    /// a line may only start one when the line above it is not key body. So
    /// each key is scanned once, from its first line. Without it, every line
    /// would scan all the lines below it.
    public static let privateKeyTail = RedactionRule(
        name: "End of a private key",
        label: "private-key",
        regex: #"(?m)^(?<!^"# + keyBodyLine + #")"#
            + #"(?:"# + keyBodyLine + #"){0,399}"#
            + keyLinePrefix + keyLine
            + #"(?:"# + keyLinePrefix + #"=[A-Za-z0-9+/]{4}[ \t]{0,40}\r?\n)?"#
            + keyLinePrefix + #"-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----"#
    )

    /// A key line above the last one: indented only, or marked and long.
    /// The two start differently, so each line is matched one way.
    private static let keyBodyLine =
        #"(?:[ \t]{0,40}"# + keyLine + #"|[ \t]{0,40}(?:>|"# + listMarker + #")"#
        + keyLinePrefix + #"[A-Za-z0-9+/=]{40,100}[ \t]{0,40}\r?\n)"#

    /// What may come before a key line: indentation, as in a YAML `key: |`
    /// block, a `> ` quote marker, as in a replied-to email or Markdown, or
    /// a list marker. A marker needs a space after it, which no base64 line
    /// has, and a numbered marker needs a dot, so matching stays linear.
    private static let keyLinePrefix = #"(?:[ \t>]|"# + listMarker + #"){0,40}"#

    /// A Markdown list marker: `- `, `* `, `+ ` or a number up to 999 and `. `.
    private static let listMarker = #"(?:[-*+]|[0-9]{1,3}\.) "#

    /// One base64 line of a key, which may end in spaces or tabs.
    private static let keyLine = #"[A-Za-z0-9+/=]{1,100}[ \t]{0,40}\r?\n"#

    /// The private half of a PuTTY key file (`.ppk`).
    ///
    /// PuTTY keys have no BEGIN line. The secret is the `Private-Lines: N`
    /// header, the base64 lines under it and the `Private-MAC` line. Each
    /// base64 line must end at a line break, so the match stops cleanly
    /// before `Private-MAC`. Each line may be indented by up to 40 spaces or
    /// tabs, as when the file is pasted into a YAML block or a note.
    public static let puttyPrivateKey = RedactionRule(
        name: "PuTTY private key",
        label: "private-key",
        regex: #"(?m)^[ \t]{0,40}Private-Lines: ?[0-9]{1,4}[ \t]*"#
            + #"(?:\r?\n[ \t]{0,40}[A-Za-z0-9+/=]{1,128}(?=[ \t]*(?:\r?\n|\z))[ \t]*){1,200}"#
            + #"(?:\r?\n[ \t]{0,40}Private-MAC: ?[0-9A-Fa-f]{1,128})?"#
    )
}

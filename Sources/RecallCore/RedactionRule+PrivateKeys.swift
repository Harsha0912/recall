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
    /// at most 400 lines of up to 100 base64 characters each. Each line may be
    /// indented by up to 40 spaces or tabs, as in a YAML `key: |` block.
    ///
    /// The lookbehind stops a match from starting in the middle of the key:
    /// a line may only start one when the line above it is not base64. So
    /// each key is scanned once, from its first line. Without it, every line
    /// would scan all the lines below it.
    public static let privateKeyTail = RedactionRule(
        name: "End of a private key",
        label: "private-key",
        regex: #"(?m)^(?<!^[ \t]{0,40}[A-Za-z0-9+/=]{1,100}\r?\n)"#
            + #"(?:[ \t]{0,40}[A-Za-z0-9+/=]{1,100}\r?\n){1,400}"#
            + #"[ \t]{0,40}-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----"#
    )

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

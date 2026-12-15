import Foundation

extension RedactionRule {
    public static let privateKey = RedactionRule(
        name: "Private key block",
        label: "private-key",
        regex: #"-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----[\s\S]*?"#
            + #"(?:-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----|\z)"#,
        requiredText: "-----BEGIN "
    )

    public static let privateKeyTail = RedactionRule(
        name: "End of a private key",
        label: "private-key",
        regex: #"(?m)^(?<!^"# + keyBodyLine + #")"#
            + #"(?:"# + keyBodyLine + #"){0,399}"#
            + keyLinePrefix + keyLine
            + #"(?:"# + keyLinePrefix + #"=[A-Za-z0-9+/]{4}[ \t]{0,40}\r?\n)?"#
            + keyLinePrefix + #"-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----"#,
        requiredText: "-----END "
    )

    private static let keyBodyLine =
        #"(?:[ \t]{0,40}"# + keyLine + #"|[ \t]{0,40}(?:>|"# + listMarker + #")"#
        + keyLinePrefix + #"[A-Za-z0-9+/=]{40,100}[ \t]{0,40}\r?\n)"#

    private static let keyLinePrefix = #"(?:[ \t>]|"# + listMarker + #"){0,40}"#

    private static let listMarker = #"(?:[-*+]|[0-9]{1,3}\.) "#

    private static let keyLine = #"[A-Za-z0-9+/=]{1,100}[ \t]{0,40}\r?\n"#

    public static let puttyPrivateKey = RedactionRule(
        name: "PuTTY private key",
        label: "private-key",
        regex: #"(?m)^[ \t]{0,40}Private-Lines: ?[0-9]{1,4}[ \t]*"#
            + #"(?:\r?\n[ \t]{0,40}[A-Za-z0-9+/=]{1,128}(?=[ \t]*(?:\r?\n|\z))[ \t]*){1,200}"#
            + #"(?:\r?\n[ \t]{0,40}Private-MAC: ?[0-9A-Fa-f]{1,128})?"#,
        requiredText: "Private-Lines:"
    )
}

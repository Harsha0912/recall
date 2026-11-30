import Foundation

extension RedactionRule {
    public static let privateKey = RedactionRule(
        name: "Private key block",
        label: "private-key",
        regex: #"-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----[\s\S]*?"#
            + #"(?:-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----|\z)"#
    )

    public static let privateKeyTail = RedactionRule(
        name: "End of a private key",
        label: "private-key",
        regex: #"(?m)^(?<!^[A-Za-z0-9+/=]{1,100}\r?\n)(?:[A-Za-z0-9+/=]{1,100}\r?\n){1,400}"#
            + #"-----END [A-Z0-9 ]{0,40}PRIVATE KEY(?: BLOCK)?-----"#
    )

    public static let puttyPrivateKey = RedactionRule(
        name: "PuTTY private key",
        label: "private-key",
        regex: #"(?m)^Private-Lines: ?[0-9]{1,4}[ \t]*"#
            + #"(?:\r?\n[A-Za-z0-9+/=]{1,128}(?=[ \t]*(?:\r?\n|\z))[ \t]*){1,200}"#
            + #"(?:\r?\nPrivate-MAC: ?[0-9A-Fa-f]{1,128})?"#
    )
}

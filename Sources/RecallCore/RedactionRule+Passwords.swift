import Foundation

extension RedactionRule {
    public static let curlUserPassword = RedactionRule(
        name: "curl user and password",
        label: "password",
        regex: #"\bcurl\b[^\n]{0,200}?(?<!\S)(?:-u|--user)(?:[ \t]{1,5}|=)("#
            + #""[^"\r\n:]{0,64}:(?:(?:[^"\\\r\n]|\\.){0,128}"|[^\r\n]{1,128})"#
            + #"|'[^'\r\n:]{0,64}:(?:(?:[^'\\\r\n]|\\.){0,128}'|[^\r\n]{1,128})"#
            + #"|[^\s"':]{0,64}:[^\s"']{1,128})"#,
        secretGroup: 1
    )

    public static let mysqlPasswordFlag = RedactionRule(
        name: "MySQL password flag",
        label: "password",
        regex: #"\bmysql(?:dump|admin|sh)?\b[^\n]{0,200}?[ \t]-p("#
            + quotedPassword + #"|[^\s-]\S{0,63})"#,
        secretGroup: 1
    )

    private static let quotedPassword =
        #""(?:(?:[^"\\\r\n]|\\.){0,256}"|[^\r\n]{1,256})"#
        + #"|'(?:(?:[^'\\\r\n]|\\.){0,256}'|[^\r\n]{1,256})"#

    private static let passwordName =
        #"(?:[A-Za-z0-9_]{0,30}(?:password|passwd|pwd|passphrase)|(?-i:[A-Z0-9_]{0,30}_PASS))"#

    public static let passwordAssignment = RedactionRule(
        name: "Password assignment",
        label: "password",
        regex: #"\b"# + passwordName + #"["']?[\t\p{Zs}]{0,40}[:=][\t\p{Zs}]{0,40}"#
            + #"("# + quotedPassword + #"|[^\s"',;\[](?:[^\r\n,;]|[,;](?=\S)){0,63})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let passwordSentence = RedactionRule(
        name: "Password in a sentence",
        label: "password",
        regex: #"\b(?:password|passcode|passphrase)[\t\p{Zs}]{1,3}(?:is|was)[\t\p{Zs}:]{1,3}"#
            + #"("# + quotedPassword + #"|[^\s"'\[]{1,64})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let passwordFlag = RedactionRule(
        name: "Password command-line flag",
        label: "password",
        regex: #"(?<!\S)--(?!(?:no|ask)-)(?:[A-Za-z0-9]{1,20}-){0,3}"#
            + #"(?:password|passwd|pwd|passphrase)[\t\p{Zs}]{1,5}"#
            + #"("# + quotedPassword + #"|[^\s"'<\[-]\S{0,127})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let passwordElement = RedactionRule(
        name: "Password XML element",
        label: "password",
        regex: #"<"# + passwordName + #">([^<\r\n\[][^<\r\n]{0,255})</"#,
        caseInsensitive: true,
        secretGroup: 1
    )
}

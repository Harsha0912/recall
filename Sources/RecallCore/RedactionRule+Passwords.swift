import Foundation

extension RedactionRule {
    public static let curlUserPassword = RedactionRule(
        name: "curl user and password",
        label: "password",
        regex: #"\bcurl\b[^\n]{0,200}?(?<!\S)(?:-u|--user)(?:[ \t]{1,5}|=)["']?"#
            + #"([^\s"':]{0,64}:[^\s"']{1,128})"#,
        secretGroup: 1
    )

    public static let mysqlPasswordFlag = RedactionRule(
        name: "MySQL password flag",
        label: "password",
        regex: #"\bmysql(?:dump|admin|sh)?\b[^\n]{0,200}?[ \t]-p([^\s-]\S{0,63})"#,
        secretGroup: 1
    )

    public static let passwordAssignment = RedactionRule(
        name: "Password assignment",
        label: "password",
        regex: #"\b[A-Za-z_]{0,30}(?:password|passwd|pwd|passphrase)["']?[ \t]{0,5}[:=][ \t]{0,5}"#
            + #"("[^"\r\n]{0,64}"|'[^'\r\n]{0,64}'|[^\s"',;\[](?:[^\r\n,;]|[,;](?=\S)){0,63})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let passwordSentence = RedactionRule(
        name: "Password in a sentence",
        label: "password",
        regex: #"\b(?:password|passcode|passphrase)[ \t]{1,3}(?:is|was)[ \t:]{1,3}"#
            + #"("[^"\r\n]{1,64}"|'[^'\r\n]{1,64}'|[^\s"'\[]{1,64})"#,
        caseInsensitive: true,
        secretGroup: 1
    )
}

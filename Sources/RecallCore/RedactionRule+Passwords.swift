import Foundation

extension RedactionRule {
    /// `curl -u user:password` or `curl --user user:password`.
    public static let curlUserPassword = RedactionRule(
        name: "curl user and password",
        label: "password",
        regex: #"\bcurl\b[^\n]{0,200}?(?<!\S)(?:-u|--user)(?:[ \t]{1,5}|=)["']?"#
            + #"([^\s"':]{0,64}:[^\s"']{1,128})"#,
        secretGroup: 1
    )

    /// `mysql -pPASSWORD`, where the password is glued to `-p`.
    ///
    /// Only on a line that runs `mysql`, `mysqldump`, `mysqladmin` or
    /// `mysqlsh`, and case sensitive, because `-P 3306` is the port and a
    /// bare `-p` asks for the password instead.
    public static let mysqlPasswordFlag = RedactionRule(
        name: "MySQL password flag",
        label: "password",
        regex: #"\bmysql(?:dump|admin|sh)?\b[^\n]{0,200}?[ \t]-p([^\s-]\S{0,63})"#,
        secretGroup: 1
    )

    /// Lines like `password: hunter2` or `DB_PASSWD="..."`.
    ///
    /// The word "password" in a sentence is left alone; it needs `:` or `=`.
    /// A password can have spaces, so an unquoted value runs to the end of the
    /// line, up to 64 characters. It stops early at a comma or semicolon
    /// followed by a space, so `password: x, port: 22` keeps the port. It
    /// never crosses a line break. A value that starts with `[` is left alone,
    /// because it is already a mask from an earlier rule.
    public static let passwordAssignment = RedactionRule(
        name: "Password assignment",
        label: "password",
        regex: #"\b[A-Za-z_]{0,30}(?:password|passwd|pwd|passphrase)["']?[ \t]{0,5}[:=][ \t]{0,5}"#
            + #"("[^"\r\n]{0,64}"|'[^'\r\n]{0,64}'|[^\s"',;\[](?:[^\r\n,;]|[,;](?=\S)){0,63})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Sentences like "my password is hunter2". Only the next word, or a
    /// quoted phrase, is masked.
    public static let passwordSentence = RedactionRule(
        name: "Password in a sentence",
        label: "password",
        regex: #"\b(?:password|passcode|passphrase)[ \t]{1,3}(?:is|was)[ \t:]{1,3}"#
            + #"("[^"\r\n]{1,64}"|'[^'\r\n]{1,64}'|[^\s"'\[]{1,64})"#,
        caseInsensitive: true,
        secretGroup: 1
    )
}

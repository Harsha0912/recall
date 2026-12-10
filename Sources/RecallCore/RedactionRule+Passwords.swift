import Foundation

extension RedactionRule {
    /// `curl -u user:password` or `curl --user user:password`.
    ///
    /// In quotes, the value can hold spaces, as in `-u 'admin:correct horse'`.
    /// The quotes are masked with it, and a backslash escapes the next
    /// character, the same way as in `quotedPassword`.
    /// A backslash right before the colon does not hide it, because curl
    /// splits the value at its first colon all the same.
    /// The shell also joins a quoted user name to an unquoted password, as in
    /// `-u 'admin':hunter2` or `-u '':hunter2`. That form is tried first, so
    /// a colon inside such quotes, as in `-u 'a:b':c`, still masks `c`.
    /// Up to 4 quoted pieces may make up the user name, as in `-u 'a'"b":c`,
    /// and the password may be unquoted or quoted, as in `-u "me":'x y'` or
    /// `-u admin:'x y'`.
    public static let curlUserPassword = RedactionRule(
        name: "curl user and password",
        label: "password",
        regex: #"\bcurl\b"# + restOfCommand
            + #"(?<!\S)(?:-u|--user)(?:[\t\p{Zs}\p{Cf}]{1,5}|=)("#
            + #"(?:'[^'\r\n]{0,64}'|"(?:[^"\\\r\n]|\\.){0,64}"){1,4}:"#
            + shellPassword
            + #"|"(?:[^"\\\r\n:]|\\(?!:).|\\(?=:)){0,64}:"#
            + #"(?:(?:[^"\\\r\n]|\\.){0,128}"|[^\r\n]{1,128})"#
            + #"|'(?:[^'\\\r\n:]|\\(?!:).|\\(?=:)){0,64}:"#
            + #"(?:(?:[^'\\\r\n]|\\.){0,128}'|[^\r\n]{1,128})"#
            + #"|[^\s"':]{0,64}:"# + shellPassword + #")"#,
        secretGroup: 1
    )

    /// A password after the colon of `curl -u`: up to 4 plain or quoted
    /// pieces that the shell joins, as in `x'y z'` or `$'y z'`.
    private static let shellPassword =
        #"(?:[^\s"']{1,128}|'[^'\r\n]{0,128}'|"(?:[^"\\\r\n]|\\.){0,128}"){1,4}"#

    /// `mysql -pPASSWORD`, where the password is glued to `-p`.
    ///
    /// Only on a line that runs `mysql`, `mysqldump`, `mysqladmin` or
    /// `mysqlsh`, and case sensitive, because `-P 3306` is the port and a
    /// bare `-p` asks for the password instead. A quoted password, as in
    /// `-p"correct horse"`, can hold spaces.
    public static let mysqlPasswordFlag = RedactionRule(
        name: "MySQL password flag",
        label: "password",
        regex: #"\bmysql(?:dump|admin|sh)?\b"# + restOfCommand + #"[\t\p{Zs}\p{Cf}]-p("#
            + quotedPassword + #"|[^\s-]\S{0,63})"#,
        secretGroup: 1
    )

    /// Up to 200 characters between a command's name and its password flag.
    /// They may cross a line break only right after a backslash, where the
    /// shell continues the command on the next line. `\v` is any line break,
    /// such as `\r` or U+2028, so a `-u` on the next command stays visible.
    private static let restOfCommand = #"(?:[^\v]|\\(?:\r\n|\v)){0,200}?"#

    /// A password in quotes, with or without the closing quote.
    ///
    /// A closed quote may hold up to 256 characters. When the closing quote
    /// is missing, the value runs to the end of the line instead, so a quote
    /// left open never leaves the password showing. A value longer than that
    /// is masked for its first 256 characters only. Inside a quote a
    /// backslash escapes the next character, so `"abc\"def"` in JSON is one
    /// password, not `abc` followed by visible text. An open quote ignores
    /// quotes on the rest of the line, so an escaped one cannot end it early.
    private static let quotedPassword =
        #""(?:(?:[^"\\\r\n]|\\.){0,256}"|[^\r\n]{1,256})"#
        + #"|'(?:(?:[^'\\\r\n]|\\.){0,256}'|[^\r\n]{1,256})"#

    /// A name for a password, such as `password`, `DB_PASSWD` or `SMTP_PASS`.
    ///
    /// A bare `pass` is too common a word, and `first_pass` is ordinary code,
    /// so `pass` only counts at the end of an uppercase name like `DB_PASS`.
    private static let passwordName =
        #"(?:[A-Za-z0-9_]{0,30}"# + spelled("password", "passwd", "pwd", "passphrase")
        + #"|(?-i:[A-Z0-9_]{0,30}"# + spelled("_PASS") + #"))"#

    /// The words as one pattern that also matches them with up to 3 zero-width
    /// characters between any two letters, as in `pass\u{200B}word`.
    private static func spelled(_ words: String...) -> String {
        let spelledWords = words.map { word in
            word.map { String($0) }.joined(separator: #"\p{Cf}{0,3}"#)
        }
        return "(?:" + spelledWords.joined(separator: "|") + ")"
    }

    /// Lines like `password: hunter2`, `DB_PASSWD="..."` or `DB_PASS=...`.
    ///
    /// The word "password" in a sentence is left alone; it needs `:` or `=`.
    /// Up to 40 spaces may sit on each side of it, for config files that line
    /// up their values. A password can have spaces, so an unquoted value runs
    /// to the end of the line, up to 64 characters. It stops early at a comma
    /// or semicolon followed by a space, so `password: x, port: 22` keeps the
    /// port. It never crosses a line break. A value that starts with `[` is
    /// left alone, because it is already a mask from an earlier rule. The
    /// gaps take any horizontal space, such as U+00A0 from `&nbsp;` or the
    /// thin and wide spaces some pages and fonts use, and zero-width
    /// characters such as U+200B that copied text often carries, but never
    /// a line break.
    public static let passwordAssignment = RedactionRule(
        name: "Password assignment",
        label: "password",
        regex: #"\b"# + passwordName + #"["']?[\t\p{Zs}\p{Cf}]{0,40}[:=][\t\p{Zs}\p{Cf}]{0,40}"#
            + #"("# + quotedPassword + #"|[^\s"',;\[](?:[^\r\n,;]|[,;](?=\S)){0,63})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Sentences like "my password is hunter2". Only the next word, or a
    /// quoted phrase, is masked. Each gap takes up to 6 characters, so a
    /// zero-width character next to each of 3 spaces still fits.
    public static let passwordSentence = RedactionRule(
        name: "Password in a sentence",
        label: "password",
        regex: #"\b"# + spelled("password", "passcode", "passphrase")
            + #"[\t\p{Zs}\p{Cf}]{1,6}(?:is|was)"#
            + #"[\t\p{Zs}\p{Cf}:]{1,6}"#
            + #"("# + quotedPassword + #"|[^\s"'\[]{1,64})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Command-line flags like `--password hunter2` or `--db-password "x y"`.
    ///
    /// `--password=hunter2` is already caught by `passwordAssignment`. A value
    /// that starts with `-` is the next flag, and one that starts with `<` is
    /// a placeholder such as `<password>` in a usage line, so both are left
    /// alone. Flags that start with `no-` or `ask-`, like `--no-password`,
    /// take no value. The gap may be any horizontal space, as in
    /// `passwordAssignment`.
    public static let passwordFlag = RedactionRule(
        name: "Password command-line flag",
        label: "password",
        regex: #"(?<!\S)--(?!(?:no|ask)-)(?:[A-Za-z0-9]{1,20}-){0,3}"#
            + spelled("password", "passwd", "pwd", "passphrase") + #"[\t\p{Zs}\p{Cf}]{1,5}"#
            + #"("# + quotedPassword + #"|[^\s"'<\[-]\S{0,127})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// XML elements like `<password>hunter2</password>` or `<db_pwd>...</db_pwd>`.
    ///
    /// Only the text between the tags is masked, so the reader can still see
    /// which element it was. The text must sit on one line, and text that
    /// starts with `[` is already a mask.
    public static let passwordElement = RedactionRule(
        name: "Password XML element",
        label: "password",
        regex: #"<"# + passwordName + #">([^<\r\n\[][^<\r\n]{0,255})</"#,
        caseInsensitive: true,
        secretGroup: 1
    )
}

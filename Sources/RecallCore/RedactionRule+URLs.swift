import Foundation

extension RedactionRule {
    /// A Slack incoming webhook. Anyone with the address can post to the channel.
    public static let slackWebhook = RedactionRule(
        name: "Slack webhook",
        label: "webhook",
        regex: #"https://hooks\.slack\.com/(?:services|workflows|triggers)/[A-Za-z0-9/_-]{8,200}"#
    )

    /// The user name and password in a URL such as `https://user:pass@host`.
    ///
    /// Both are masked and the host stays readable. The user may be empty
    /// (`redis://:pass@host`). The password may contain `/` and `@`, so the
    /// match runs to the last `@` before the host. It may not contain `?` or
    /// `#`, so an email address in a query string is not mistaken for one.
    ///
    /// The scheme is at most 32 characters and must start a word. With an
    /// unbounded scheme, `a.a.a.a...` took 83 seconds for 50,000 characters.
    public static let urlCredentials = RedactionRule(
        name: "URL with credentials",
        label: "password",
        regex: #"(?<![A-Za-z0-9+.-])[A-Za-z][A-Za-z0-9+.-]{0,31}://"#
            + #"([^\s:/@]{0,64}:[^\s?#]{1,128})@(?=[A-Za-z0-9\[])"#,
        secretGroup: 1
    )

    /// A password in a URL query or fragment, such as `?pass=hunter2`.
    public static let urlPasswordParameter = RedactionRule(
        name: "Password in a URL query",
        label: "password",
        regex: #"[?&#;](?:pass|passwd|password|pwd|pw)=([^&#\s]{1,128})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Tokens, one-time codes and signatures in a URL query or fragment, such
    /// as `?token=...`, `&code=...` or `X-Amz-Signature=...`. Values shorter
    /// than 6 characters are left alone, because `?code=US` is not a secret.
    public static let urlTokenParameter = RedactionRule(
        name: "Token in a URL query",
        label: "token",
        regex: #"[?&#;](?:token|access_token|refresh_token|id_token|code|sig|signature"#
            + #"|x-amz-signature|x-amz-security-token|client_secret|api_key|apikey)"#
            + #"=([^&#\s]{6,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )
}

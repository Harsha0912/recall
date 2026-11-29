import Foundation

extension RedactionRule {
    /// The rules every `Redactor` uses unless you pass your own.
    ///
    /// To add a rule, write a new `static let` below and add it to this list.
    /// Order matters: bigger patterns go first so a smaller rule does not mask
    /// half of a secret and leave the rest visible to the bigger rule.
    public static let builtIn: [RedactionRule] = [
        privateKey,
        urlCredentials,
        jsonWebToken,
        openAIOrAnthropicKey,
        gitHubToken,
        awsAccessKey,
        googleAPIKey,
        slackToken,
        huggingFaceToken,
        stripeKey,
        bearerToken,
        keyAssignment,
        passwordAssignment,
        cardNumber,
    ]

    /// A whole PEM private key block. If the END line is missing, because the
    /// key was cut off on screen, everything after BEGIN is masked to be safe.
    public static let privateKey = RedactionRule(
        name: "PEM private key",
        label: "private-key",
        regex: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?"#
            + #"(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#
    )

    /// The password in a URL such as `https://user:pass@host`.
    /// The user name and password are both masked; the host stays readable.
    public static let urlCredentials = RedactionRule(
        name: "URL with credentials",
        label: "password",
        regex: #"\b[a-zA-Z][a-zA-Z0-9+.-]*://([^\s/:@\[\]]+:[^\s/@\[\]]+)@"#,
        secretGroup: 1
    )

    /// A JSON Web Token: three base64url parts, the first two starting with `eyJ`.
    public static let jsonWebToken = RedactionRule(
        name: "JSON Web Token",
        label: "token",
        regex: #"\beyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}"#
    )

    /// OpenAI keys (`sk-...`, `sk-proj-...`) and Anthropic keys (`sk-ant-...`).
    public static let openAIOrAnthropicKey = RedactionRule(
        name: "OpenAI or Anthropic key",
        label: "api-key",
        regex: #"\bsk-[A-Za-z0-9_-]{20,}"#
    )

    /// GitHub tokens: `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` and fine-grained `github_pat_`.
    public static let gitHubToken = RedactionRule(
        name: "GitHub token",
        label: "api-key",
        regex: #"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})"#
    )

    /// AWS access key IDs. `AKIA` is a long-term key, `ASIA` a temporary one.
    public static let awsAccessKey = RedactionRule(
        name: "AWS access key",
        label: "api-key",
        regex: #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#
    )

    /// Google API keys always start with `AIza` and are 39 characters long.
    public static let googleAPIKey = RedactionRule(
        name: "Google API key",
        label: "api-key",
        regex: #"\bAIza[0-9A-Za-z_-]{35}"#
    )

    /// Slack bot, user and app tokens such as `xoxb-...` and `xoxp-...`.
    public static let slackToken = RedactionRule(
        name: "Slack token",
        label: "api-key",
        regex: #"\bxox[abposr]-[A-Za-z0-9-]{10,}"#
    )

    /// Hugging Face access tokens.
    public static let huggingFaceToken = RedactionRule(
        name: "Hugging Face token",
        label: "api-key",
        regex: #"\bhf_[A-Za-z0-9]{30,}"#
    )

    /// Stripe secret, publishable and restricted keys, live or test.
    public static let stripeKey = RedactionRule(
        name: "Stripe key",
        label: "api-key",
        regex: #"\b(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#
    )

    /// The token after `Bearer` in an HTTP Authorization header.
    public static let bearerToken = RedactionRule(
        name: "Bearer token",
        label: "token",
        regex: #"\bBearer\s+([A-Za-z0-9._~+/=-]{16,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Lines like `api_key = 9fQ2...` or `"client_secret": "..."`.
    ///
    /// A name with key, token or secret in it is not proof on its own, so the
    /// value must also be long and look random.
    public static let keyAssignment = RedactionRule(
        name: "Key, token or secret assignment",
        label: "api-key",
        regex: #"\b[A-Za-z0-9_.-]*(?:key|token|secret)[A-Za-z0-9_.-]*"#
            + #"["']?\s*[:=]\s*["']?([A-Za-z0-9_+/=.-]{20,})"#,
        caseInsensitive: true,
        secretGroup: 1,
        isSecret: SecretChecks.looksRandom
    )

    /// Lines like `password: hunter2` or `DB_PASSWD="..."`.
    /// The word "password" in a sentence is left alone; it needs `:` or `=`.
    public static let passwordAssignment = RedactionRule(
        name: "Password assignment",
        label: "password",
        regex: #"\b[A-Za-z_]*(?:password|passwd|pwd|passphrase)["']?\s*[:=]\s*"#
            + #"("[^"\n]*"|'[^'\n]*'|[^\s,;"']+)"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Payment card numbers: 13 to 19 digits, maybe split by spaces or dashes,
    /// that also pass the Luhn checksum.
    public static let cardNumber = RedactionRule(
        name: "Payment card number",
        label: "card",
        regex: #"\b(?:\d[ -]?){12,18}\d\b"#,
        isSecret: SecretChecks.isCardNumber
    )
}

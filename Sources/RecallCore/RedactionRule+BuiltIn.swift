import Foundation

extension RedactionRule {
    /// The rules every `Redactor` uses unless you pass your own.
    ///
    /// To add a rule, write a new `static let` in one of the
    /// `RedactionRule+*.swift` files and add it to this list. Order matters:
    /// bigger patterns go first so a smaller rule does not mask half of a
    /// secret and leave the rest visible to the bigger rule.
    public static let builtIn: [RedactionRule] = [
        // RedactionRule+PrivateKeys.swift
        privateKey,
        privateKeyTail,
        puttyPrivateKey,
        // RedactionRule+URLs.swift
        slackWebhook,
        urlCredentials,
        urlPasswordParameter,
        urlTokenParameter,
        // This file
        jsonWebToken,
        openAIOrAnthropicKey,
        gitHubToken,
        awsAccessKey,
        googleAPIKey,
        slackToken,
        gitLabToken,
        webhookSecret,
        googleOAuthClientSecret,
        huggingFaceToken,
        stripeKey,
        sendGridKey,
        npmToken,
        bearerToken,
        basicAuthorization,
        keyAssignment,
        // RedactionRule+Passwords.swift
        curlUserPassword,
        mysqlPasswordFlag,
        passwordAssignment,
        passwordSentence,
        passwordFlag,
        passwordElement,
        // RedactionRule+Cards.swift
        cardNumber,
    ]

    /// Lets a key continue on the next line, for a key that a narrow window
    /// wrapped. The next line must hold nothing but key characters, and only
    /// one line is taken, so ordinary text below a key stays readable.
    static func wrapped(_ keyCharacters: String) -> String {
        #"(?:\r?\n"# + keyCharacters + #"{1,100}(?=\r?\n|\z))?"#
    }

    /// A JSON Web Token: three base64url parts, the first two starting with `eyJ`.
    ///
    /// The lookbehind means a match can only start at the beginning of a run
    /// of token characters. With `\b` instead, `eyJ-eyJ-eyJ-...` gave a start
    /// at every `eyJ`, and 50,000 characters took 55 seconds.
    public static let jsonWebToken = RedactionRule(
        name: "JSON Web Token",
        label: "token",
        regex: #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}"#
    )

    /// OpenAI keys (`sk-...`, `sk-proj-...`) and Anthropic keys (`sk-ant-...`).
    public static let openAIOrAnthropicKey = RedactionRule(
        name: "OpenAI or Anthropic key",
        label: "api-key",
        regex: #"\bsk-[A-Za-z0-9_-]{20,}"# + wrapped("[A-Za-z0-9_-]")
    )

    /// GitHub tokens: `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` and fine-grained `github_pat_`.
    /// The `|` and U+00D8 are there because screen OCR reads a capital I as
    /// `|` and a zero as a slashed O.
    public static let gitHubToken = RedactionRule(
        name: "GitHub token",
        label: "api-key",
        regex: #"\b(?:gh[pousr]_[A-Za-z0-9|\u00D8]{36,}|github_pat_[A-Za-z0-9_|\u00D8]{22,})"#
            + wrapped(#"[A-Za-z0-9_|\u00D8]"#)
    )

    /// AWS access key IDs. `AKIA` is a long-term key, `ASIA` a temporary one.
    /// They are always 20 characters, so there is no line-wrap case.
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

    /// Slack bot, user and app tokens such as `xoxb-...` and `xoxp-...`,
    /// refresh tokens (`xoxe-`) and app-level tokens (`xapp-`). Screen OCR can
    /// read the first `o` as a zero, as in `x0xb-`, and the rest the same way
    /// as in `gitHubToken`.
    public static let slackToken = RedactionRule(
        name: "Slack token",
        label: "api-key",
        regex: #"\b(?:x[o0]x[abposre]|xapp)-[A-Za-z0-9|\u00D8-]{10,}"#
            + wrapped(#"[A-Za-z0-9|\u00D8-]"#)
    )

    /// GitLab personal access tokens. Newer ones have dotted parts at the end.
    public static let gitLabToken = RedactionRule(
        name: "GitLab token",
        label: "api-key",
        regex: #"\bglpat-[A-Za-z0-9_-]{20,}(?:\.[0-9a-z]{2,12}){0,2}"# + wrapped("[A-Za-z0-9_-]")
    )

    /// Webhook signing secrets from Stripe and Svix: `whsec_` and then base64.
    public static let webhookSecret = RedactionRule(
        name: "Webhook signing secret",
        label: "api-key",
        regex: #"\bwhsec_[A-Za-z0-9+/=]{24,}"# + wrapped("[A-Za-z0-9+/=]")
    )

    /// Google OAuth client secrets: `GOCSPX-` and then about 28 characters.
    public static let googleOAuthClientSecret = RedactionRule(
        name: "Google OAuth client secret",
        label: "api-key",
        regex: #"\bGOCSPX-[A-Za-z0-9_-]{24,}"#
    )

    /// Hugging Face access tokens.
    public static let huggingFaceToken = RedactionRule(
        name: "Hugging Face token",
        label: "api-key",
        regex: #"\bhf_[A-Za-z0-9]{30,}"# + wrapped("[A-Za-z0-9]")
    )

    /// Stripe secret, publishable and restricted keys, live or test.
    public static let stripeKey = RedactionRule(
        name: "Stripe key",
        label: "api-key",
        regex: #"\b(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"# + wrapped("[A-Za-z0-9]")
    )

    /// SendGrid API keys: `SG.`, 22 characters, a dot, then 43 characters.
    /// The lookahead means a longer run of key characters is not a match, so a
    /// key is never half masked. A key split over two lines is not masked.
    public static let sendGridKey = RedactionRule(
        name: "SendGrid API key",
        label: "api-key",
        regex: #"\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}(?![A-Za-z0-9_-])"#
    )

    /// npm access tokens: `npm_` and then exactly 36 letters and digits.
    public static let npmToken = RedactionRule(
        name: "npm access token",
        label: "api-key",
        regex: #"\bnpm_[A-Za-z0-9]{36}\b"#
    )

    /// The token after `Bearer` in an HTTP Authorization header. The gap may
    /// be any horizontal space, such as U+00A0 from `&nbsp;`, or a zero-width
    /// character such as U+200B, but not a line break.
    public static let bearerToken = RedactionRule(
        name: "Bearer token",
        label: "token",
        regex: #"\bBearer[\t\p{Zs}\p{Cf}]{1,5}([A-Za-z0-9._~+/=-]{16,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// The base64 `user:password` after `Authorization: Basic`. Only the
    /// header form counts, because the word Basic is common in plain text.
    /// Quotes are allowed around both, as in `{'Authorization': 'Basic ...'}`.
    /// The gaps may be any horizontal space, as for `bearerToken`.
    public static let basicAuthorization = RedactionRule(
        name: "Basic authorization",
        label: "password",
        regex: #"\bAuthorization["']?:[\t\p{Zs}\p{Cf}]{0,5}["']?Basic[\t\p{Zs}\p{Cf}]{1,5}"#
            + #"([A-Za-z0-9+/]{8,}={0,2})(?![A-Za-z0-9_-])"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    /// Lines like `api_key = 9fQ2...` or `"client_secret": "..."`.
    ///
    /// A name with key, token or secret in it is not proof on its own, so the
    /// value must also be long and look random. The name may be at most 40
    /// characters on each side of the keyword, and the lookbehind only lets a
    /// match start at the beginning of a name. Without those two limits,
    /// `word-word-word-...` took 33 seconds for 50,000 characters.
    public static let keyAssignment = RedactionRule(
        name: "Key, token or secret assignment",
        label: "api-key",
        regex: #"(?<![A-Za-z0-9_.-])[A-Za-z0-9_.-]{0,40}?(?:key|token|secret)[A-Za-z0-9_.-]{0,40}"#
            + #"["']?\s{0,5}[:=]\s{0,5}["']?([A-Za-z0-9_+/=.-]{20,})"#,
        caseInsensitive: true,
        secretGroup: 1,
        isSecret: SecretChecks.looksRandom
    )
}

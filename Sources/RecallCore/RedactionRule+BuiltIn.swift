import Foundation

extension RedactionRule {
    public static let builtIn: [RedactionRule] = [
        privateKey,
        privateKeyTail,
        puttyPrivateKey,
        slackWebhook,
        urlCredentials,
        urlPasswordParameter,
        urlTokenParameter,
        jsonWebToken,
        openAIOrAnthropicKey,
        gitHubToken,
        awsAccessKey,
        googleAPIKey,
        slackToken,
        huggingFaceToken,
        stripeKey,
        sendGridKey,
        npmToken,
        bearerToken,
        keyAssignment,
        curlUserPassword,
        mysqlPasswordFlag,
        passwordAssignment,
        passwordSentence,
        passwordFlag,
        passwordElement,
        // RedactionRule+Cards.swift
        cardNumber,
    ]

    static func wrapped(_ keyCharacters: String) -> String {
        #"(?:\r?\n"# + keyCharacters + #"{1,100}(?=\r?\n|\z))?"#
    }

    public static let jsonWebToken = RedactionRule(
        name: "JSON Web Token",
        label: "token",
        regex: #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}"#
    )

    public static let openAIOrAnthropicKey = RedactionRule(
        name: "OpenAI or Anthropic key",
        label: "api-key",
        regex: #"\bsk-[A-Za-z0-9_-]{20,}"# + wrapped("[A-Za-z0-9_-]")
    )

    public static let gitHubToken = RedactionRule(
        name: "GitHub token",
        label: "api-key",
        regex: #"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})"#
            + wrapped("[A-Za-z0-9_]")
    )

    public static let awsAccessKey = RedactionRule(
        name: "AWS access key",
        label: "api-key",
        regex: #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#
    )

    public static let googleAPIKey = RedactionRule(
        name: "Google API key",
        label: "api-key",
        regex: #"\bAIza[0-9A-Za-z_-]{35}"#
    )

    public static let slackToken = RedactionRule(
        name: "Slack token",
        label: "api-key",
        regex: #"\bxox[abposr]-[A-Za-z0-9-]{10,}"# + wrapped("[A-Za-z0-9-]")
    )

    public static let huggingFaceToken = RedactionRule(
        name: "Hugging Face token",
        label: "api-key",
        regex: #"\bhf_[A-Za-z0-9]{30,}"# + wrapped("[A-Za-z0-9]")
    )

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

    /// The token after `Bearer` in an HTTP Authorization header.
    public static let bearerToken = RedactionRule(
        name: "Bearer token",
        label: "token",
        regex: #"\bBearer[ \t]{1,5}([A-Za-z0-9._~+/=-]{16,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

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

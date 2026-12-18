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
        curlUserPassword,
        mysqlPasswordFlag,
        passwordAssignment,
        passwordSentence,
        passwordFlag,
        passwordElement,
        pinSentence,
        cardNumberSentence,
        cardNumber,
        urlRandomParameter,
    ]

    static let assignmentSign = #"[:=\x{FF1A}\x{FF1D}]"#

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
        regex: #"\b(?:gh[pousr]_[A-Za-z0-9|\u00D8]{36,}|github_pat_[A-Za-z0-9_|\u00D8]{22,})"#
            + wrapped(#"[A-Za-z0-9_|\u00D8]"#)
    )

    public static let awsAccessKey = RedactionRule(
        name: "AWS access key",
        label: "api-key",
        regex: #"\b(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Za-z0-9_])"#
    )

    public static let googleAPIKey = RedactionRule(
        name: "Google API key",
        label: "api-key",
        regex: #"\bAIza[0-9A-Za-z_-]{35}"#
    )

    public static let slackToken = RedactionRule(
        name: "Slack token",
        label: "api-key",
        regex: #"\b(?:x[o0]x[abposre]|xapp)-[A-Za-z0-9|\u00D8-]{10,}"#
            + wrapped(#"[A-Za-z0-9|\u00D8-]"#)
    )

    public static let gitLabToken = RedactionRule(
        name: "GitLab token",
        label: "api-key",
        regex: #"\bglpat-[A-Za-z0-9_-]{20,}(?:\.[0-9a-z]{2,12}){0,2}"# + wrapped("[A-Za-z0-9_-]")
    )

    public static let webhookSecret = RedactionRule(
        name: "Webhook signing secret",
        label: "api-key",
        regex: #"\bwhsec_[A-Za-z0-9+/=]{24,}"# + wrapped("[A-Za-z0-9+/=]")
    )

    public static let googleOAuthClientSecret = RedactionRule(
        name: "Google OAuth client secret",
        label: "api-key",
        regex: #"\bGOCSPX-[A-Za-z0-9_-]{24,}"#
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

    public static let sendGridKey = RedactionRule(
        name: "SendGrid API key",
        label: "api-key",
        regex: #"\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}(?![A-Za-z0-9_-])"#
    )

    public static let npmToken = RedactionRule(
        name: "npm access token",
        label: "api-key",
        regex: #"\bnpm_[A-Za-z0-9]{36}(?![A-Za-z0-9_])"#
    )

    public static let bearerToken = RedactionRule(
        name: "Bearer token",
        label: "token",
        regex: #"\bBearer[\t\p{Zs}\p{Cf}]{1,5}([A-Za-z0-9._~+/=-]{16,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let basicAuthorization = RedactionRule(
        name: "Basic authorization",
        label: "password",
        regex: #"\bAuthorization["']?:[\t\p{Zs}\p{Cf}]{0,5}["']?Basic[\t\p{Zs}\p{Cf}]{1,5}"#
            + #"([A-Za-z0-9+/]{8,}={0,2})(?![A-Za-z0-9_-])"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let keyAssignment = RedactionRule(
        name: "Key, token or secret assignment",
        label: "api-key",
        regex: #"(?<![A-Za-z0-9_.-])[A-Za-z0-9_.-]{0,40}?(?:key|token|secret)[A-Za-z0-9_.-]{0,40}"#
            + #"["']?\s{0,5}"# + assignmentSign + #"\s{0,5}["']?([A-Za-z0-9_+/=.-]{20,})"#,
        caseInsensitive: true,
        secretGroup: 1,
        isSecret: SecretChecks.looksRandom
    ).requiringAssignmentSeparator()
}

import Foundation

extension RedactionRule {
    public static let slackWebhook = RedactionRule(
        name: "Slack webhook",
        label: "webhook",
        regex: #"https://hooks\.slack\.com/(?:services|workflows|triggers)/[A-Za-z0-9/_-]{8,200}"#
    )

    public static let urlCredentials = RedactionRule(
        name: "URL with credentials",
        label: "password",
        regex: #"(?<![A-Za-z0-9+.-])[A-Za-z][A-Za-z0-9+.-]{0,31}://"#
            + #"([^\s:/@]{0,64}:[^\s?#]{1,128})@(?=[A-Za-z0-9\[])"#,
        secretGroup: 1,
        requiredText: "@"
    )

    public static let urlPasswordParameter = RedactionRule(
        name: "Password in a URL query",
        label: "password",
        regex: #"[?&#;](?:pass|passwd|password|pwd|pw)=([^&#\s]{1,128})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let urlTokenParameter = RedactionRule(
        name: "Token in a URL query",
        label: "token",
        regex: #"[?&#;](?:token|access_token|refresh_token|id_token|code|sig|signature"#
            + #"|x-amz-signature|x-amz-security-token|client_secret|api_key|apikey)"#
            + #"=([^&#\s]{6,})"#,
        caseInsensitive: true,
        secretGroup: 1
    )

    public static let urlRandomParameter = RedactionRule(
        name: "Random value in a URL query",
        label: "token",
        regex: #"[?&#;][A-Za-z0-9_.\[\]-]{1,64}=([^&#\s]{16,})"#,
        secretGroup: 1,
        isSecret: RedactionRule.hasRandomRun
    )

    static func hasRandomRun(_ value: String) -> Bool {
        let runs = value.split { character in
            !(character.isASCII && (character.isLetter || character.isNumber))
                && character != "_" && character != "-"
        }
        return runs.contains { $0.count >= 16 && SecretChecks.looksRandom(String($0)) }
    }
}

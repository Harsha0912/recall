import Foundation
import Testing

@testable import RecallDrive

private let client = GoogleClient(id: "id-1.apps.googleusercontent.com", secret: "s/1+2")

private func signIn() throws -> GoogleSignIn {
    GoogleSignIn(
        client: client,
        redirect: try #require(URL(string: "http://127.0.0.1:53682")),
        verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
        state: "state-1"
    )
}

private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
}

private func form(_ request: URLRequest) -> [String: String] {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    let pairs = body.split(separator: "&").map { pair in
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1].removingPercentEncoding ?? "" : "")
    }
    return Dictionary(uniqueKeysWithValues: pairs)
}

@Test func theChallengeIsTheRFC7636Example() throws {
    #expect(try signIn().challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
}

@Test func theSignInAddressAsksOnlyForTheAppFolderWithPKCE() throws {
    let url = try signIn().authorizationURL()

    #expect(url.host == "accounts.google.com")
    let items = query(url)
    #expect(items["scope"] == "https://www.googleapis.com/auth/drive.appdata")
    #expect(items["code_challenge"] == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    #expect(items["code_challenge_method"] == "S256")
    #expect(items["state"] == "state-1")
    #expect(items["redirect_uri"] == "http://127.0.0.1:53682")
    #expect(items["access_type"] == "offline")
    #expect(items["client_secret"] == nil)
}

@Test func theCallbackGivesTheCodeOnlyForTheSameSignIn() throws {
    let sign = try signIn()
    let good = try #require(URL(string: "http://127.0.0.1:53682/?state=state-1&code=4/abc"))
    let other = try #require(URL(string: "http://127.0.0.1:53682/?state=evil&code=4/abc"))
    let refused = try #require(
        URL(string: "http://127.0.0.1:53682/?state=state-1&error=access_denied")
    )
    let forged = try #require(URL(string: "http://127.0.0.1:53682/?error=access_denied"))
    let empty = try #require(URL(string: "http://127.0.0.1:53682/?state=state-1"))

    #expect(try sign.code(fromCallback: good) == "4/abc")
    #expect(throws: SignInError.stateMismatch) { try sign.code(fromCallback: other) }
    #expect(throws: SignInError.refused("access_denied")) { try sign.code(fromCallback: refused) }
    #expect(throws: SignInError.noCode) { try sign.code(fromCallback: empty) }
    #expect(throws: SignInError.stateMismatch) { try sign.code(fromCallback: forged) }
}

@Test func theTokenRequestsSendTheVerifierAndEncodeEveryValue() throws {
    let exchange = try signIn().tokenRequest(code: "4/a b")
    let refresh = try GoogleSignIn.refreshRequest(client: client, refreshToken: "1//r")

    #expect(exchange.url?.absoluteString == "https://oauth2.googleapis.com/token")
    #expect(exchange.httpMethod == "POST")
    #expect(
        form(exchange) == [
            "code": "4/a b",
            "code_verifier": "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            "client_id": "id-1.apps.googleusercontent.com",
            "client_secret": "s/1+2",
            "redirect_uri": "http://127.0.0.1:53682",
            "grant_type": "authorization_code",
        ]
    )
    #expect(form(refresh)["grant_type"] == "refresh_token")
    #expect(form(refresh)["refresh_token"] == "1//r")
    let body = String(decoding: exchange.httpBody ?? Data(), as: UTF8.self)
    #expect(!body.contains("+") && !body.contains(" "))
}

@Test func tokensDecodeFromGooglesAnswer() throws {
    let json = #"{"access_token":"ya29.x","expires_in":3599,"refresh_token":"1//r","scope":"s"}"#

    let tokens = try JSONDecoder().decode(GoogleTokens.self, from: Data(json.utf8))

    #expect(tokens == GoogleTokens(accessToken: "ya29.x", expiresIn: 3599, refreshToken: "1//r"))
}

@Test func aBuildWithoutTheClientHasNoGoogleSignIn() {
    let both: [String: Any] = [GoogleClient.idKey: "id", GoogleClient.secretKey: "secret"]
    let noSecret: [String: Any] = [GoogleClient.idKey: "id"]

    #expect(GoogleClient.fromInfo(both) == GoogleClient(id: "id", secret: "secret"))
    #expect(GoogleClient.fromInfo(noSecret) == nil)
    #expect(GoogleClient.fromInfo(nil) == nil)
}

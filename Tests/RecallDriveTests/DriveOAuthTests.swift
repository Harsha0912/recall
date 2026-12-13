import CryptoKit
import Foundation
import Testing

@testable import RecallDrive

private let redirect = "http://127.0.0.1:57123/oauth2/callback"
private let grant =
    #"{"access_token":"access","refresh_token":"rotated","token_type":"Bearer","expires_in":3600}"#
private let refreshed = #"{"access_token":"new","token_type":"Bearer","expires_in":1800}"#

@MainActor
private final class Browser {
    var page: URL?
    var expectedState: String?

    func callback(
        state: String,
        start: @escaping @Sendable (URL) async throws -> Void
    ) async throws -> (code: String, redirect: URL) {
        let url = try #require(URL(string: redirect))
        expectedState = state
        try await start(url)
        return ("code+&=%", url)
    }
}

private actor Google {
    var requests: [URLRequest] = []
    let body: String
    let status: Int

    init(_ body: String, status: Int = 200) {
        self.body = body
        self.status = status
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let http = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (Data(body.utf8), http)
    }

    func form(path: String = "token") throws -> [String: String] {
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/\(path)")
        let contentType = request.value(forHTTPHeaderField: "Content-Type")
        #expect(contentType == "application/x-www-form-urlencoded")
        let data = try #require(request.httpBody)
        let query = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "+", with: " ")
        return try fields(URLComponents(string: "?" + query))
    }
}

private func fields(_ components: URLComponents?) throws -> [String: String] {
    let items = try #require(components?.queryItems)
    var result: [String: String] = [:]
    for item in items {
        #expect(result[item.name] == nil)
        result[item.name] = item.value
    }
    return result
}

@MainActor
@Test func driveSignInBindsTheBrowserGrantToTheTokenExchange() async throws {
    let browser = Browser()
    let google = Google(grant)
    let oauth = DriveOAuth(clientID: "desktop", callback: browser.callback, send: google.send)
    let before = Date()
    let tokens = try await oauth.authorize { url in
        browser.page = url
        return true
    }
    #expect(tokens.accessToken == "access")
    #expect(tokens.refreshToken == "rotated")
    #expect(tokens.expiresAt >= before.addingTimeInterval(3600))
    #expect(tokens.expiresAt <= Date().addingTimeInterval(3600))

    let page = try #require(browser.page)
    #expect(page.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
    let params = try fields(URLComponents(url: page, resolvingAgainstBaseURL: false))
    #expect(params["client_id"] == "desktop")
    #expect(params["response_type"] == "code")
    #expect(params["scope"] == "https://www.googleapis.com/auth/drive.appdata")
    #expect(params["access_type"] == "offline")
    #expect(params["prompt"] == "consent")
    #expect(params["redirect_uri"] == redirect)
    #expect(params["state"] == browser.expectedState)
    #expect(params["code_challenge_method"] == "S256")

    let form = try await google.form()
    let verifier = try #require(form["code_verifier"])
    #expect(verifier.count == 43)
    #expect(params["state"] != verifier)
    #expect(!page.absoluteString.contains(verifier))
    let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
    let challenge = digest.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    #expect(params["code_challenge"] == challenge)
    #expect(
        form == [
            "grant_type": "authorization_code", "client_id": "desktop", "code": "code+&=%",
            "code_verifier": verifier, "redirect_uri": redirect,
        ]
    )
}

@MainActor
@Test func driveSignInRequiresOfflineAccessAndRejectsOtherScopes() async throws {
    let browser = Browser()
    for response in [
        refreshed,
        #"{"access_token":"a","refresh_token":"r","token_type":"Bearer","scope":"https://www.googleapis.com/auth/drive","expires_in":60}"#,
    ] {
        let oauth = DriveOAuth(
            clientID: "desktop",
            callback: browser.callback,
            send: Google(response).send
        )
        await #expect(throws: DriveOAuth.Failure.response) {
            try await oauth.authorize { _ in true }
        }
    }
}

private func client(_ google: Google) -> DriveOAuth {
    DriveOAuth(
        clientID: "desktop",
        callback: { _, _ in
            Issue.record("Unexpected browser sign-in")
            throw CancellationError()
        },
        send: google.send
    )
}

@Test func driveRefreshRetainsOrReplacesTheRefreshToken() async throws {
    let google = Google(refreshed)
    let tokens = try await client(google).refresh("old+&=%")
    #expect(tokens.accessToken == "new")
    #expect(tokens.refreshToken == "old+&=%")
    let form = try await google.form()
    #expect(
        form == [
            "client_id": "desktop", "grant_type": "refresh_token", "refresh_token": "old+&=%",
        ]
    )
    let rotated = try await client(Google(grant)).refresh("old")
    #expect(rotated.refreshToken == "rotated")
}

@Test func driveRevokeKeepsCredentialsOutOfTheURL() async throws {
    let google = Google("")
    try await client(google).revoke("old+&=%")
    let form = try await google.form(path: "revoke")
    #expect(form == ["token": "old+&=%"])
}

@Test func driveOAuthDoesNotExposeGoogleErrors() async {
    let invalid = Google(#"{"error":"invalid_grant","error_description":"sensitive"}"#, status: 400)
    await #expect(throws: DriveError.signedOut) {
        try await client(invalid).refresh("expired")
    }
    await #expect(throws: DriveError.http(status: 503)) {
        try await client(Google("sensitive", status: 503)).revoke("token")
    }
    await #expect(throws: DriveOAuth.Failure.response) {
        try await client(Google("sensitive")).refresh("old")
    }
}

@MainActor
@Test func driveSignInStopsBeforeTheExchangeIfTheBrowserCannotOpen() async {
    let browser = Browser()
    let google = Google(grant)
    let oauth = DriveOAuth(clientID: "desktop", callback: browser.callback, send: google.send)
    await #expect(throws: DriveLoopbackError.browser) {
        try await oauth.authorize { _ in false }
    }
    let requests = await google.requests
    #expect(requests.isEmpty)
}

@Test func driveOAuthSuppressesTransportDetails() async {
    let oauth = DriveOAuth(
        clientID: "desktop",
        callback: { _, _ in throw CancellationError() },
        send: { _ in throw NSError(domain: "sensitive", code: 1) }
    )
    await #expect(throws: DriveOAuth.Failure.connection) {
        try await oauth.refresh("old")
    }
}

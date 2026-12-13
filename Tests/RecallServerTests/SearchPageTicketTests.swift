import Foundation
import Testing

@testable import RecallServer

@Test func aTicketWorksOnceThenNeverAgain() throws {
    let tickets = SearchPageTickets()
    let ticket = try tickets.issue()

    #expect(ticket.count == 64)
    #expect(tickets.redeem(ticket))
    #expect(!tickets.redeem(ticket))
    #expect(!tickets.redeem(String(repeating: "0", count: 64)))
}

@Test func aTicketStopsWorkingAfterTwoMinutes() throws {
    let tickets = SearchPageTickets()
    let start = Date()
    let ticket = try tickets.issue(now: start)

    #expect(!tickets.redeem(ticket, now: start.addingTimeInterval(121)))
}

@Test func onlyTheNewestTwentyTicketsAreKept() throws {
    let tickets = SearchPageTickets()
    let start = Date()
    let first = try tickets.issue(now: start)
    for offset in 1...SearchPageTickets.maxWaiting {
        _ = try tickets.issue(now: start.addingTimeInterval(Double(offset)))
    }

    #expect(!tickets.redeem(first, now: start.addingTimeInterval(30)))
}

@Test func theFullTradeGivesThePageAReadOnlyToken() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let ticket = try await test.send("/v1/ui/ticket", method: "POST", token: test.token)
    let ticketText = try #require(ticket.json?["ticket"] as? String)
    #expect(ticket.json?["path"] as? String == "/ui/#ticket=\(ticketText)")

    let body = try JSONSerialization.data(withJSONObject: ["ticket": ticketText])
    let origin = ["Origin": "http://127.0.0.1:\(test.port)", "Content-Type": "application/json"]
    let session = try await test.fetch(
        "/v1/ui/session",
        method: "POST",
        headers: origin,
        body: body
    )
    let again = try await test.fetch(
        "/v1/ui/session",
        method: "POST",
        headers: origin,
        body: body
    )

    #expect(session.status == 200)
    let json = try JSONSerialization.jsonObject(with: session.body) as? [String: Any]
    let pageToken = try #require(json?["token"] as? String)
    #expect(pageToken.count == 64)
    #expect(pageToken != test.token)
    #expect(again.status == 403)
    #expect(!String(decoding: again.body, as: UTF8.self).contains(test.token))
}

@Test func thePageTokenReadsButCannotChangeAnything() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let pageToken = try await tradeTicket(test)

    let (appsStatus, _) = try await test.send("/v1/apps", token: pageToken)
    let (recordingStatus, _) = try await test.send("/v1/recording", token: pageToken)
    let (controlStatus, controlJSON) = try await test.send(
        "/v1/control",
        method: "POST",
        token: pageToken,
        body: Data(#"{"paused": true}"#.utf8)
    )
    let (ticketStatus, ticketJSON) = try await test.send(
        "/v1/ui/ticket",
        method: "POST",
        token: pageToken
    )

    #expect(appsStatus == 200)
    #expect(recordingStatus == 200)
    #expect(controlStatus == 403)
    #expect(errorCode(controlJSON) == "read_only_token")
    #expect(ticketStatus == 403)
    #expect(errorCode(ticketJSON) == "read_only_token")
    #expect(try test.queries.recordingControl.read().paused == false)
}

@Test func theServerTokenStillControlsAfterAPageOpens() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    _ = try await tradeTicket(test)

    let (status, json) = try await test.send(
        "/v1/control",
        method: "POST",
        token: test.token,
        body: Data(#"{"paused": true}"#.utf8)
    )

    #expect(status == 200)
    #expect(json?["paused"] as? Bool == true)
    #expect(try test.queries.recordingControl.read().paused)
}

@Test func rotatingTheServerTokenLocksOutAnOpenPage() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let pageToken = try await tradeTicket(test)

    try ServerToken(dataDirectory: test.folder).rotate()
    let (oldStatus, oldJSON) = try await test.send("/v1/apps", token: pageToken)
    let newPageToken = try await tradeTicket(test)
    let (newStatus, _) = try await test.send("/v1/apps", token: newPageToken)

    #expect(oldStatus == 401)
    #expect(errorCode(oldJSON) == "unauthorized")
    #expect(newPageToken != pageToken)
    #expect(newStatus == 200)
}

@Test func aWrongTokenIsUnauthorizedNotReadOnly() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    _ = try await tradeTicket(test)
    let wrong = String(repeating: "0", count: 64)

    let (getStatus, getJSON) = try await test.send("/v1/apps", token: wrong)
    let (postStatus, postJSON) = try await test.send(
        "/v1/control",
        method: "POST",
        token: wrong,
        body: Data(#"{"paused": true}"#.utf8)
    )

    #expect(getStatus == 401)
    #expect(errorCode(getJSON) == "unauthorized")
    #expect(postStatus == 401)
    #expect(errorCode(postJSON) == "unauthorized")
}

@Test func thePageTokenCannotUseMCP() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let pageToken = try await tradeTicket(test)
    let message = Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#.utf8)

    let (status, json) = try await test.send(
        "/mcp",
        method: "POST",
        token: pageToken,
        body: message
    )

    #expect(status == 403)
    #expect(errorCode(json) == "read_only_token")
}

private func errorCode(_ json: [String: Any]?) -> String? {
    (json?["error"] as? [String: Any])?["code"] as? String
}

private func tradeTicket(_ test: TestServer) async throws -> String {
    let fragment = try #require(try test.server.searchPageURL()?.fragment)
    let ticket = String(fragment.dropFirst("ticket=".count))
    let body = try JSONSerialization.data(withJSONObject: ["ticket": ticket])
    let (status, json) = try await test.send("/v1/ui/session", method: "POST", body: body)
    #expect(status == 200)
    return try #require(json?["token"] as? String)
}

@Test func aTicketNeedsTheToken() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, _) = try await test.send("/v1/ui/ticket", method: "POST")

    #expect(status == 401)
}

@Test(arguments: [#"{"ticket": "nope"}"#, "not json", ""])
func aBadTicketGetsNoToken(body: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.send(
        "/v1/ui/session",
        method: "POST",
        body: Data(body.utf8)
    )

    #expect(status == 403)
    #expect((json?["error"] as? [String: Any])?["code"] as? String == "bad_ticket")
}

@Test func anotherSiteCannotTradeATicket() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let fragment = try #require(try test.server.searchPageURL()?.fragment)
    let ticket = fragment.dropFirst("ticket=".count)

    let body = #"{"ticket": "\#(ticket)"}"#
    let response = try await RawHTTP.send(
        "POST /v1/ui/session HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\n"
            + "Origin: https://evil.example\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)",
        port: test.port
    )

    #expect(response.hasPrefix("HTTP/1.1 403"))
    #expect(response.contains("origin_not_allowed"))
    #expect(!response.contains(test.token))
}

@Test func theOwnOriginMustMatchTheHostExactly() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let mismatched = try await RawHTTP.send(
        "GET /v1/apps HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\n"
            + "Origin: http://localhost:\(test.port)\r\nAuthorization: Bearer \(test.token)\r\n\r\n",
        port: test.port
    )
    let matched = try await RawHTTP.send(
        "GET /v1/apps HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\n"
            + "Origin: http://127.0.0.1:\(test.port)\r\nAuthorization: Bearer \(test.token)\r\n\r\n",
        port: test.port
    )

    #expect(mismatched.hasPrefix("HTTP/1.1 403"))
    #expect(matched.hasPrefix("HTTP/1.1 200"))
}

@Test func theServerMakesLinksOnlyWhileRunning() async throws {
    let test = try await TestServer.start()

    let link = try #require(try test.server.searchPageURL())
    #expect(link.absoluteString.hasPrefix("http://127.0.0.1:\(test.port)/ui/#ticket="))
    #expect(!link.absoluteString.contains(test.token))

    test.stop()
    #expect(try test.server.searchPageURL() == nil)
}

@Test func theCLILinkComesFromTheRunningServer() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let link = try await SearchPageLink.request(port: Int(test.port), token: test.token)

    #expect(link.absoluteString.hasPrefix("http://127.0.0.1:\(test.port)/ui/#ticket="))
    await #expect(throws: SearchPageLink.Failure.self) {
        try await SearchPageLink.request(port: Int(test.port), token: "wrong")
    }
}
